import SwiftUI

private struct QueueSongInfoActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var queueSongInfo: (() -> Void)? {
        get { self[QueueSongInfoActionKey.self] }
        set { self[QueueSongInfoActionKey.self] = newValue }
    }
}

enum PlaybackPanelKind: Hashable {
    case queue
    case lyrics

    var title: String { self == .queue ? "待播清单" : "歌词" }
}

struct PlaybackPanelActions {
    let visible: PlaybackPanelKind?
    let canShowQueue: Bool
    let canShowLyrics: Bool
    let toggle: (PlaybackPanelKind) -> Void
    var immersiveVisible = false
    var toggleImmersive: (() -> Void)?
}

private struct PlaybackPanelActionsKey: FocusedValueKey {
    typealias Value = PlaybackPanelActions
}

extension FocusedValues {
    var playbackPanelActions: PlaybackPanelActions? {
        get { self[PlaybackPanelActionsKey.self] }
        set { self[PlaybackPanelActionsKey.self] = newValue }
    }
}

struct PlaybackPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let kind: PlaybackPanelKind
    let client: Navidrome
    let playback: Playback
    var immersive = false
    var miniPlayer = false

    @Environment(Library.self) private var library: Library?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.showSongInLibrary) private var showSongInLibrary
    @Environment(\.showPlaybackSongLocation) private var showPlaybackSongLocation
    @LocalState private var infoSongs: SongInfoSequence?
    @LocalState private var newPlaylistSong: Song?
    @LocalState private var editablePlaylists: Result<[MusicPlaylist], Error>?
    @LocalState private var playlistRetry = 0
    @LocalState private var addingToPlaylist = false
    @LocalState private var playlistIssue: String?
    @LocalState private var songActionIssue: String?
    @LocalState private var lyricsResponse: (request: LyricsRequest, result: Result<Lyrics?, Error>)?
    @LocalState private var retry = 0
    @LocalState private var dropTarget: UUID?
    @LocalState private var selectedEntry: UUID?
    @LocalState private var positionedQueue = false
    @LocalState private var queueMenuInset: CGFloat = 24
    @LocalState private var requestedQueueFocus: QueueFocus?
    @LocalState private var queueScrollPosition = ScrollPosition()
    @LocalState private var queueScrollOffset: CGFloat = 0
    @LocalState private var coveredQueueIDs: Set<UUID> = []
    @FocusState private var focusedEntry: QueueFocus?

    private enum QueueFocus: Hashable {
        case upcoming(UUID)
        case recommendation(String)

        var entryID: UUID? {
            if case .upcoming(let id) = self { return id }
            return nil
        }
    }

    private var queueFocusOrder: [QueueFocus] {
        let upcoming = playback.upcoming.map { QueueFocus.upcoming($0.id) }
        guard showsAutoplay, !playback.autoplayLoading, playback.autoplayIssue == nil else { return upcoming }
        return upcoming + playback.autoplaySongs.map { .recommendation($0.id) }
    }

    private var showsAutoplay: Bool {
        playback.autoplayEnabled && !playback.isRadio && playback.current != nil
    }

    private enum QueueAnchor: Hashable {
        case upcoming
    }

    private struct LyricsRequest: Equatable {
        let session: UUID
        let songID: String
        let itemID: UUID
        let attempt: Int
        let offline: Bool
        let customRevision: Int
    }

    private struct PlaylistRequest: Equatable {
        let session: UUID
        let revision: Int
        let retry: Int
    }

    private var currentPlaylistRequest: PlaylistRequest? {
        guard kind == .queue, let library, !library.restoredOffline,
              library.client?.sessionID == client.sessionID else { return nil }
        return PlaylistRequest(session: client.sessionID, revision: library.playlistRevision, retry: playlistRetry)
    }

    private var currentLyricsRequest: LyricsRequest? {
        guard kind == .lyrics, !playback.isRadio, let song = playback.current else { return nil }
        return LyricsRequest(session: client.sessionID, songID: song.id, itemID: playback.itemID,
                             attempt: retry, offline: library?.restoredOffline == true,
                             customRevision: library?.customLyricsRevision ?? 0)
    }

    var body: some View {
        let lyricsRequest = currentLyricsRequest
        let playlistRequest = currentPlaylistRequest
        VStack(alignment: .leading, spacing: 0) {
            if kind == .queue {
                queueHeader
                queue
            } else {
                lyricsContent(for: lyricsRequest)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: isEnabled) {
            if !isEnabled {
                dropTarget = nil
                requestQueueFocus(nil)
            }
        }
        .background {
            if !immersive && !miniPlayer { Rectangle().fill(.regularMaterial) }
        }
        .sheet(item: $infoSongs) { sequence in
            if let library {
                sequence.view(using: client).environment(library)
            }
        }
        .sheet(item: $newPlaylistSong) { song in
            PlaylistCreationSheet(client: client, songs: [song])
        }
        .task(id: playlistRequest) {
            editablePlaylists = nil
            guard playlistRequest != nil else { return }
            do {
                let playlists = try await client.editablePlaylists()
                try Task.checkCancellation()
                editablePlaylists = .success(playlists)
            } catch {
                if !Task.isCancelled { editablePlaylists = .failure(error) }
            }
        }
        .alert("无法添加到播放列表", isPresented: Binding(
            get: { playlistIssue != nil }, set: { if !$0 { playlistIssue = nil } }
        )) {
            Button("好", role: .cancel) { playlistIssue = nil }
        } message: {
            Text(playlistIssue ?? "")
        }
        .alert("无法更新喜爱歌曲", isPresented: Binding(
            get: { songActionIssue != nil }, set: { if !$0 { songActionIssue = nil } }
        )) {
            Button("好", role: .cancel) { songActionIssue = nil }
        } message: {
            Text(songActionIssue ?? "")
        }
        .task(id: lyricsRequest) {
            guard let lyricsRequest, !Task.isCancelled, lyricsRequest == currentLyricsRequest else { return }
            do {
                let result = try await client.displayLyrics(songID: lyricsRequest.songID, offline: lyricsRequest.offline)
                try Task.checkCancellation()
                guard lyricsRequest == currentLyricsRequest else { return }
                lyricsResponse = (lyricsRequest, .success(result))
            } catch {
                if !Task.isCancelled, lyricsRequest == currentLyricsRequest {
                    lyricsResponse = (lyricsRequest, .failure(error))
                }
            }
        }
    }

    private var queueHeader: some View {
        let compactHeader = immersive || miniPlayer
        let controlHeight: CGFloat = miniPlayer ? 35 : 36
        let enabledTint = isMainPanel ? Color.musicRed : .pulse
        let action = playback.autoplayEnabled ? "关闭自动连播" : "打开自动连播"
        let transitionTitle = immersive ? "自动过渡" : "歌曲过渡"
        return HStack(spacing: 8) {
            Button(action: playback.toggleAutoplay) {
                HStack(spacing: 5) {
                    Image(systemName: "infinity")
                        .font(isMainPanel ? .system(size: 14.75, weight: .medium) : MusicTypography.itemTitle)
                    if compactHeader { Text("自动连播") }
                }
                    .font(MusicTypography.itemTitle)
                    .foregroundStyle(playback.autoplayEnabled ? (immersive ? Color.black : .white) : .primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: controlHeight)
                    .background(immersive && playback.autoplayEnabled ? .white.opacity(0.78) : .clear, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(playback.isRadio)
            .glassEffect(playback.autoplayEnabled && !immersive ? .regular.tint(enabledTint).interactive() : .regular.interactive(),
                         in: Capsule())
            .accessibilityLabel(action)
            .help(action)
            .accessibilityAddTraits(playback.autoplayEnabled ? .isSelected : [])
            Button {
                playback.crossfadeEnabled.toggle()
            } label: {
                HStack(spacing: 5) {
                    songTransitionGlyph
                    if compactHeader { Text(transitionTitle) }
                }
                .font(MusicTypography.itemTitle)
                .foregroundStyle(playback.crossfadeEnabled ? (immersive ? Color.black : .white) : .primary)
                .frame(maxWidth: .infinity)
                .frame(height: controlHeight)
                .background(immersive && playback.crossfadeEnabled ? .white.opacity(0.78) : .clear, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(playback.isRadio)
            .glassEffect(playback.crossfadeEnabled && !immersive ? .regular.tint(enabledTint).interactive() : .regular.interactive(),
                         in: Capsule())
            .accessibilityLabel(transitionTitle)
            .accessibilityAddTraits(playback.crossfadeEnabled ? .isSelected : [])
            .help(playback.crossfadeEnabled ? "关闭歌曲过渡" : "打开歌曲过渡")
        }
        .padding(.horizontal, 10)
        .padding(.top, immersive ? 0 : miniPlayer ? 6 : 8)
        .padding(.bottom, immersive ? 8 : miniPlayer ? 6 : 3)
        .background {
            if miniPlayer { WindowDragRegion() }
        }
    }

    private var songTransitionGlyph: some View {
        Canvas { context, _ in
            let left = Path(ellipseIn: CGRect(x: 1.2, y: 1.8, width: 10.2, height: 10.4))
            context.stroke(left, with: .foreground, lineWidth: 1.6)

            var right = Path(ellipseIn: CGRect(x: 8.85, y: 1.1, width: 11.8, height: 11.8))
            right.addEllipse(in: CGRect(x: 12.3, y: 4.55, width: 4.9, height: 4.9))
            context.fill(right, with: .foreground, style: FillStyle(eoFill: true))
        }
        .frame(width: 21, height: 14)
        .accessibilityHidden(true)
    }

    private var isMainPanel: Bool { !immersive && !miniPlayer }

    private var usesSoftRecommendationInk: Bool {
        isMainPanel && colorScheme == .light && colorSchemeContrast == .standard
    }

    private var queueArtworkSize: CGFloat { miniPlayer ? 36 : 34 }

    private var queueArtworkSpacing: CGFloat { miniPlayer ? 9 : 12 }

    private var queueRowHeight: CGFloat { miniPlayer ? 48 : 47 }

    private var queueRowSeparatorInset: CGFloat { miniPlayer ? 44 : queueArtworkSize + queueArtworkSpacing }

    private var queueLeadingInset: CGFloat { miniPlayer ? 12 : 16 }

    private var queue: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !playback.previousPlays.isEmpty {
                            queueHistory
                        }
                        upcomingQueue
                            .frame(minHeight: geometry.size.height, alignment: .topLeading)
                            .id(QueueAnchor.upcoming)
                            .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { measured in
                                guard measured, !positionedQueue else { return }
                                positionedQueue = true
                                if !playback.previousPlays.isEmpty {
                                    proxy.scrollTo(QueueAnchor.upcoming, anchor: .top)
                                }
                            }
                    }
                    .padding(.leading, queueLeadingInset)
                    .padding(.trailing, isMainPanel ? 15 : 12)
                }
                .scrollPosition($queueScrollPosition)
                .onScrollGeometryChange(for: CGFloat.self) { $0.visibleRect.minY } action: { _, offset in
                    if miniPlayer && isEnabled { queueScrollOffset = offset }
                }
                .onChange(of: isEnabled) { _, enabled in
                    guard miniPlayer else { return }
                    let currentIDs = Set(playback.queueEntries.map(\.id))
                    if !enabled {
                        coveredQueueIDs = currentIDs
                    } else if !coveredQueueIDs.isEmpty && coveredQueueIDs.isDisjoint(with: currentIDs) {
                        proxy.scrollTo(QueueAnchor.upcoming, anchor: .top)
                    } else {
                        queueScrollPosition.scrollTo(y: max(0, queueScrollOffset))
                    }
                }
                .onChange(of: requestedQueueFocus) { _, entry in
                    if let entry {
                        proxy.scrollTo(entry, anchor: entry.entryID == nil ? .bottom : nil)
                    }
                }
                .onChange(of: focusedEntry) { _, entry in
                    if let entry {
                        proxy.scrollTo(entry, anchor: entry.entryID == nil ? .bottom : nil)
                    }
                }
                .onChange(of: playback.upcoming.map(\.id)) { _, entries in
                    if let selectedEntry, !entries.contains(selectedEntry) { self.selectedEntry = nil }
                }
                .onChange(of: queueFocusOrder) { _, entries in
                    if let focusedEntry, !entries.contains(focusedEntry) { self.focusedEntry = nil }
                    if let requestedQueueFocus, !entries.contains(requestedQueueFocus) {
                        self.requestedQueueFocus = nil
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { geometry in
            let fullWidth = MainPlaybackPanelLayout.maximumWidth - MainPlaybackPanelLayout.separatorWidth
            return max(8, 24 - max(0, fullWidth - geometry.size.width) / 3)
        } action: { queueMenuInset = $0 }
    }

    private var queueHistory: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("历史记录", hasTracks: true, clear: playback.clearHistory)
            let history = playback.previousPlays
            let revision = playback.historyRevision
            ForEach(Array(history.indices.reversed()), id: \.self) { index in
                let song = history[index]
                trackRow(song) {
                    track(song)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { playHistoryRow(at: index, revision: revision) }
                        .focusable(isEnabled)
                        .focusedValue(\.queueSongInfo, !isEnabled || library == nil ? nil : {
                            showHistoryInfo(index: index, revision: revision)
                        })
                        .onKeyPress(.return) {
                            playHistoryRow(at: index, revision: revision) ? .handled : .ignored
                        }
                        .onDeleteCommand { playback.removePreviousPlay(at: index, revision: revision) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAction(named: "播放") { playHistoryRow(at: index, revision: revision) }
                        .accessibilityAction(named: "从历史记录移除") {
                            playback.removePreviousPlay(at: index, revision: revision)
                        }
                } actions: {
                    historyActions(song, index: index, revision: revision)
                }
                .contextMenu { historyActions(song, index: index, revision: revision) }
                Divider().padding(.leading, queueRowSeparatorInset)
            }
        }
        .padding(.bottom, 12)
    }

    @ViewBuilder private func historyActions(_ song: Song, index: Int, revision: Int) -> some View {
        Button("播放") { playHistoryRow(at: index, revision: revision) }
        Button("插播") { enqueueHistoryRow(at: index, revision: revision) }
        Button("从历史记录移除", role: .destructive) {
            playback.removePreviousPlay(at: index, revision: revision)
        }
        songActions(song) {
            showHistoryInfo(index: index, revision: revision)
        }
    }

    private func historySong(at index: Int, revision: Int) -> Song? {
        let history = playback.previousPlays
        guard revision == playback.historyRevision, history.indices.contains(index) else { return nil }
        return history[index]
    }

    @discardableResult
    private func playHistoryRow(at index: Int, revision: Int) -> Bool {
        guard let song = historySong(at: index, revision: revision) else { return false }
        playback.replayHistory(song, using: client)
        return true
    }

    private func enqueueHistoryRow(at index: Int, revision: Int) {
        guard let song = historySong(at: index, revision: revision) else { return }
        playback.enqueue(song, next: true, using: client)
    }

    private func showHistoryInfo(index: Int, revision: Int) {
        let history = playback.previousPlays
        guard revision == playback.historyRevision, history.indices.contains(index) else { return }
        infoSongs = SongInfoSequence(songs: Array(history.reversed()), index: history.endIndex - 1 - index)
    }

    private var upcomingQueue: some View {
        let upcoming = playback.upcoming
        return LazyVStack(alignment: .leading, spacing: 0) {
            if playback.isRadio, let current = playback.current {
                Text("正在播放").font(MusicTypography.sectionTitle)
                    .padding(.vertical, 8)
                track(current)
                    .frame(minHeight: 48)
                if playback.canResumeMusic(using: client) {
                    Button("继续播放原队列", systemImage: "list.bullet") {
                        playback.resumeMusic(using: client)
                    }
                    .buttonStyle(.glass)
                    .padding(.top, 8)
                }
            } else if !upcoming.isEmpty {
                sectionHeader("继续播放", hasTracks: true, clear: playback.clearUpcoming)
                ForEach(upcoming) { entry in
                    queueRow(entry)
                }
            } else if !showsAutoplay {
                sectionHeader("继续播放", hasTracks: false, clear: playback.clearUpcoming)
                Text("队列中无音乐。").font(MusicTypography.body).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }

            if showsAutoplay {
                autoplaySection
            }
        }
        .padding(.bottom, 12)
    }

    @ViewBuilder private var autoplaySection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("自动连播", systemImage: "infinity")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary.opacity(usesSoftRecommendationInk ? 0.85 : 1))
                .accessibilityAddTraits(.isHeader)
            Text(playback.songStationSeed.map { "来自：\($0.title)" } ?? "将播放类似歌曲")
                .font(isMainPanel ? MusicTypography.body : immersive ? .system(size: 12) : MusicTypography.metadata)
                .foregroundStyle(isMainPanel ? .tertiary : .secondary)
                .offset(x: isMainPanel ? -1 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, immersive ? 2 : isMainPanel ? 8 : 6)
        .padding(.bottom, immersive ? 11 : isMainPanel ? 10.5 : 9)
        .contentShape(Rectangle())
        .contextMenu {
            Button("清除自动连播", action: playback.clearAutoplayRecommendations)
                .disabled(playback.autoplaySongs.isEmpty)
        }
        .accessibilityAction(named: "清除自动连播") {
            if !playback.autoplaySongs.isEmpty { playback.clearAutoplayRecommendations() }
        }
        if playback.autoplayLoading {
            ProgressView().controlSize(.small)
                .accessibilityLabel("正在加载自动连播")
        } else if let issue = playback.autoplayIssue {
            Text(issue).font(MusicTypography.metadata).foregroundStyle(.secondary)
            Button("重试", action: playback.retryAutoplay).buttonStyle(.borderless)
        } else if playback.autoplaySongs.isEmpty {
            Text("暂无推荐歌曲").font(MusicTypography.metadata).foregroundStyle(.secondary)
        } else {
            Divider()
                .padding(.leading, miniPlayer ? 0 : -queueLeadingInset)
            let recommendations = playback.autoplaySongs
            ForEach(recommendations) { song in
                recommendationRow(song)
            }
        }
    }

    private func recommendationRow(_ song: Song) -> some View {
        let target = QueueFocus.recommendation(song.id)
        return VStack(spacing: 0) {
            trackRow(song, recommendation: true) {
                Button { _ = playRecommendation(song) } label: { track(song, recommendation: true) }
                    .buttonStyle(.plain)
                    .focusable(isEnabled)
                    .focused($focusedEntry, equals: target)
                    .onKeyPress(.upArrow) { moveQueueFocus(from: target, by: -1) }
                    .onKeyPress(.downArrow) { moveQueueFocus(from: target, by: 1) }
                    .focusedValue(\.queueSongInfo, !isEnabled || library == nil ? nil : { showAutoplayInfo(song) })
                    .onKeyPress(.return) {
                        playRecommendation(song) ? .handled : .ignored
                    }
                    .onDeleteCommand { removeRecommendation(song, movesFocus: true) }
                    .accessibilityAction(named: "从队列中移除") { removeRecommendation(song) }
            } actions: {
                autoplayActions(song)
            }
            .contextMenu { autoplayActions(song) }
            Divider().padding(.leading, queueRowSeparatorInset)
        }
        .id(target)
        .onChange(of: requestedQueueFocus, initial: true) { _, request in
            consumeQueueFocus(request, for: target)
        }
    }

    private var canActOnRecommendations: Bool {
        isEnabled && playback.client?.sessionID == client.sessionID
    }

    @discardableResult
    private func playRecommendation(_ song: Song) -> Bool {
        guard canActOnRecommendations, playback.autoplaySongs.contains(where: { $0.id == song.id }) else { return false }
        playback.playAutoplaySong(song)
        return true
    }

    private func trackRow<Content: View, Actions: View>(_ song: Song, recommendation: Bool = false,
                                                        @ViewBuilder content: () -> Content,
                                                        @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 4) {
            content()
            Menu(content: actions) {
                Label {
                    Text("更多操作")
                } icon: {
                    if recommendation && isMainPanel,
                       let symbol = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: 15, weight: .medium)) {
                        Image(nsImage: symbol)
                    } else {
                        Image(systemName: "ellipsis")
                    }
                }
                    .labelStyle(.iconOnly)
                    .frame(width: 23, height: 26)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .tint(.secondary)
            .accessibilityLabel("更多操作：\(song.title)")
            .padding(.trailing, isMainPanel ? queueMenuInset : 0)
            .offset(x: recommendation && isMainPanel ? 1.25 : 0)
        }
        .frame(minHeight: queueRowHeight)
    }

    @ViewBuilder private func autoplayActions(_ song: Song) -> some View {
        Button("从队列中移除", role: .destructive) { removeRecommendation(song) }
        Button("插播") { playback.enqueueAutoplaySong(id: song.id, next: true, using: client) }
        Button("最后播放") { playback.enqueueAutoplaySong(id: song.id, next: false, using: client) }
        songActions(song) {
            showAutoplayInfo(song)
        }
    }

    private func showAutoplayInfo(_ song: Song) {
        guard canActOnRecommendations else { return }
        let recommendations = playback.autoplaySongs
        guard let index = recommendations.firstIndex(where: { $0.id == song.id }) else { return }
        infoSongs = SongInfoSequence(songs: recommendations, index: index)
    }

    private func queueRow(_ entry: QueueEntry) -> some View {
        let target = QueueFocus.upcoming(entry.id)
        return VStack(spacing: 0) {
            trackRow(entry.song) {
                track(entry.song)
                    .onTapGesture(count: 2) { playQueueEntry(entry.id) }
                    .simultaneousGesture(TapGesture().onEnded {
                        selectedEntry = entry.id
                        requestedQueueFocus = nil
                        focusedEntry = target
                    })
                    .focusable(isEnabled)
                    .focused($focusedEntry, equals: target)
                    .onChange(of: requestedQueueFocus, initial: true) { _, request in
                        consumeQueueFocus(request, for: target)
                    }
                    .focusedValue(\.queueSongInfo, !isEnabled || library == nil ? nil : { showQueueInfo(entry) })
                    .onDeleteCommand { removeQueueEntry(entry.id, movesFocus: true) }
                    .onKeyPress(.upArrow) { moveQueueFocus(from: target, by: -1) }
                    .onKeyPress(.downArrow) { moveQueueFocus(from: target, by: 1) }
                    .onKeyPress(.return) {
                        playQueueEntry(entry.id)
                        return .handled
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selectedEntry == entry.id ? .isSelected : [])
                    .accessibilityAction(named: "播放") { playQueueEntry(entry.id) }
                    .accessibilityAction(named: "从待播清单移除") { removeQueueEntry(entry.id) }
                    .accessibilityAction(named: "插播") { playback.promoteUpcoming(id: entry.id) }
                    .accessibilityAction(named: "移到上一项") { playback.moveUpcoming(entry.id, by: -1) }
                    .accessibilityAction(named: "移到下一项") { playback.moveUpcoming(entry.id, by: 1) }
            } actions: {
                queueActions(entry)
            }
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(dropTarget == entry.id ? Color.pulse.opacity(0.12)
                          : selectedEntry == entry.id ? Color.accentColor.opacity(0.18) : .clear)
            }
            .contentShape(Rectangle())
            .draggable("pulse-queue:" + entry.id.uuidString)
            .dropDestination(for: String.self) { items, location in
                acceptQueueReorder(items, onto: entry.id, y: location.y)
            } isTargeted: { targeted in
                if targeted && isEnabled { dropTarget = entry.id }
                else if dropTarget == entry.id { dropTarget = nil }
            }
            .contextMenu { queueActions(entry) }
            Divider().padding(.leading, queueRowSeparatorInset)
        }
        .id(target)
    }

    private func acceptQueueReorder(_ items: [String], onto target: UUID, y: CGFloat) -> Bool {
        let prefix = "pulse-queue:"
        guard isEnabled, items.count == 1, let item = items.first, item.hasPrefix(prefix),
              let id = UUID(uuidString: String(item.dropFirst(prefix.count))) else { return false }
        return playback.moveUpcoming(id, onto: target, after: y >= queueRowHeight / 2)
    }

    @ViewBuilder private func queueActions(_ entry: QueueEntry) -> some View {
        Button("播放") { playQueueEntry(entry.id) }
        Divider()
        Button("从队列中移除", role: .destructive) { removeQueueEntry(entry.id) }
        let upcoming = playback.upcoming
        if let index = upcoming.firstIndex(where: { $0.id == entry.id }), let first = upcoming.first {
            Button("插播") { playback.promoteUpcoming(id: entry.id) }
                .disabled(first.id == entry.id && entry.playsNext)
            Button("移到上一项") { playback.moveUpcoming(entry.id, by: -1) }
                .disabled(index == upcoming.startIndex)
            Button("移到下一项") { playback.moveUpcoming(entry.id, by: 1) }
                .disabled(index + 1 == upcoming.endIndex)
        }
        songActions(entry.song, albumTrack: entry.albumTrack) { showQueueInfo(entry) }
    }

    private func showQueueInfo(_ entry: QueueEntry) {
        let entries = playback.upcoming
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            infoSongs = SongInfoSequence(songs: entries.map(\.song), index: index - entries.startIndex)
        } else {
            infoSongs = SongInfoSequence(songs: [entry.song], index: 0)
        }
    }

    private func moveQueueFocus(from row: QueueFocus, by distance: Int) -> KeyPress.Result {
        guard isEnabled else { return .ignored }
        let rows = queueFocusOrder
        guard let position = rows.firstIndex(of: row), rows.indices.contains(position + distance) else { return .ignored }
        let target = rows[position + distance]
        selectedEntry = target.entryID
        requestedQueueFocus = target
        return .handled
    }

    private func consumeQueueFocus(_ request: QueueFocus?, for row: QueueFocus) {
        guard isEnabled, request == row else { return }
        focusedEntry = row
        requestedQueueFocus = nil
    }

    private func playQueueEntry(_ id: UUID) {
        let entries = playback.upcoming
        let position = entries.firstIndex { $0.id == id }
        let next = position.flatMap { entries.dropFirst($0 - entries.startIndex + 1).first?.id }
        let shouldKeepFocus = focusedEntry == .upcoming(id)
        playback.playUpcoming(id: id)
        if selectedEntry == id { selectedEntry = next }
        if shouldKeepFocus { requestQueueFocus(next.map(QueueFocus.upcoming)) }
    }

    private func removeQueueEntry(_ id: UUID, movesFocus: Bool = false) {
        removeQueueRow(.upcoming(id), movesFocus: movesFocus) {
            playback.removeUpcoming(id: id)
        }
    }

    private func removeRecommendation(_ song: Song, movesFocus: Bool = false) {
        guard canActOnRecommendations else { return }
        removeQueueRow(.recommendation(song.id), movesFocus: movesFocus) {
            playback.removeAutoplaySong(song)
        }
    }

    private func removeQueueRow(_ row: QueueFocus, movesFocus: Bool, action: () -> Void) {
        let rows = queueFocusOrder
        guard let index = rows.firstIndex(of: row) else { return }
        let adjacent = rows.dropFirst(index + 1).first ?? rows.prefix(index).last
        let shouldKeepFocus = movesFocus || focusedEntry == row
        action()
        if let id = row.entryID, selectedEntry == id { selectedEntry = adjacent?.entryID }
        if shouldKeepFocus { requestQueueFocus(adjacent) }
    }

    private func requestQueueFocus(_ row: QueueFocus?) {
        requestedQueueFocus = row
        if row == nil { focusedEntry = nil }
    }

    @ViewBuilder private func songActions(_ song: Song, albumTrack: QueueEntry.AlbumTrack? = nil,
                                          showInfo: @escaping () -> Void) -> some View {
        Divider()
        PlaylistDestinationMenu(playlists: editablePlaylists, create: {
            guard canEditQueueLibrary, !addingToPlaylist else { return }
            newPlaylistSong = song
        }, add: { id in
            Task { await add(song, to: id) }
        }, retry: {
            playlistRetry += 1
        }, isAvailable: canEditQueueLibrary && !addingToPlaylist)
        if let library {
            Button("显示简介", action: showInfo)
            let favorite = library.isSongFavorite(song)
            Button(favorite ? "取消喜爱" : "喜爱") {
                Task { await toggleQueueFavorite(song) }
            }
            .disabled(!canEditQueueLibrary || !library.canEditFavorites)
        }
        let recommendsLess = playback.recommendsLess(song, using: client)
        Button(recommendsLess ? "撤销减少推荐" : "减少推荐") {
            toggleQueueRecommendationPreference(song)
        }
        .disabled(!canActOnRecommendations)
        Button("创建电台", systemImage: "dot.radiowaves.left.and.right") {
            startQueueStation(song)
        }
        .disabled(!canActOnRecommendations || !playback.canStartSongStation(song, using: client))
        if let showSongInLibrary {
            Divider()
            ForEach([SongLibraryLocation.album, .artist], id: \.self) { location in
                Button("前往\(location.rawValue)") {
                    guard library?.client?.sessionID == client.sessionID else { return }
                    if let albumTrack, let showPlaybackSongLocation {
                        guard playback.client?.sessionID == client.sessionID else { return }
                        showPlaybackSongLocation(SongLocationRequest(song: song, location: location,
                                                                     albumTrack: albumTrack))
                    } else {
                        showSongInLibrary(song, location)
                    }
                }
                    .disabled(!location.isAvailable(for: song))
            }
        }
        ShareLink(item: song.shareText) {
            Label("分享", systemImage: "square.and.arrow.up")
        }
    }

    private func toggleQueueRecommendationPreference(_ song: Song) {
        guard canActOnRecommendations else { return }
        playback.toggleRecommendLess(song, using: client)
    }

    private func startQueueStation(_ song: Song) {
        guard canActOnRecommendations else { return }
        playback.startSongStation(song, using: client)
    }

    private var canEditQueueLibrary: Bool { isEnabled && currentPlaylistRequest != nil }

    private func toggleQueueFavorite(_ song: Song) async {
        guard canEditQueueLibrary, let library else { return }
        do {
            try await library.toggleFavorite(song, using: client)
        } catch {
            if library.client?.sessionID == client.sessionID { songActionIssue = error.localizedDescription }
        }
    }

    private func add(_ song: Song, to playlistID: String) async {
        guard !addingToPlaylist, canEditQueueLibrary else { return }
        addingToPlaylist = true
        defer { addingToPlaylist = false }
        do {
            try await client.addToPlaylist(id: playlistID, songIDs: [song.id])
            if library?.client?.sessionID == client.sessionID { library?.playlistRevision += 1 }
        } catch {
            if library?.client?.sessionID == client.sessionID { playlistIssue = error.localizedDescription }
        }
    }

    private func sectionHeader(_ label: String, hasTracks: Bool, clear: @escaping () -> Void) -> some View {
        HStack {
            Text(label).font(MusicTypography.sectionTitle)
            Spacer()
            Button("清除", action: clear).buttonStyle(.borderless)
                .foregroundStyle(immersive ? Color.pulse : Color.primary)
                .disabled(!hasTracks)
                .accessibilityLabel("清除\(label)")
        }
        .padding(.top, 8)
    }

    private func track(_ song: Song, recommendation: Bool = false) -> some View {
        let softInk = recommendation && usesSoftRecommendationInk
        let compactMetadata = isMainPanel && recommendation
        return HStack(spacing: queueArtworkSpacing) {
            Artwork(client: client, id: song.coverArt, size: queueArtworkSize)
                .offset(x: compactMetadata ? -1 : 0)
            VStack(alignment: .leading, spacing: compactMetadata ? 0 : 2) {
                Text(song.title)
                    .font(compactMetadata ? MusicTypography.body : isMainPanel ? .system(size: 14) : MusicTypography.itemTitle)
                    .foregroundStyle(.primary.opacity(softInk ? 0.85 : 1))
                    .lineLimit(1)
                Text([song.artist, song.album].compactMap { $0 }.joined(separator: " — ")).font(MusicTypography.metadata)
                    .foregroundStyle(.secondary.opacity(softInk ? 0.95 : 1)).lineLimit(1)
            }
            .offset(x: compactMetadata ? -1 : 0, y: compactMetadata ? -1 : 0)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func lyricsContent(for request: LyricsRequest?) -> some View {
        let result = lyricsResponse?.request == request ? lyricsResponse?.result : nil
        if playback.current == nil {
            Text("播放歌曲并在此处查看歌词。")
                .font(MusicTypography.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if request != nil && result == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if case .success(let lyrics?)? = result {
            LyricsView(lyrics: lyrics, playback: playback, credits: playback.current?.lyricCredits, foreground: .primary,
                       textSize: miniPlayer ? 24 : 22, sidebar: !miniPlayer, miniPlayer: miniPlayer)
                .id(playback.itemID)
                .padding(.horizontal, miniPlayer ? 14 : 0)
        } else if case .failure(let error)? = result {
            ContentUnavailableView {
                Label("无法加载歌词", systemImage: "quote.bubble")
            } description: {
                Text(error.localizedDescription)
            } actions: {
                Button("重试") { retry += 1 }
            }
        } else {
            ContentUnavailableView("暂无歌词", systemImage: "quote.bubble")
        }
    }
}
