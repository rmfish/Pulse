import AppKit
import SwiftUI

enum MusicDisplaySize: String, CaseIterable {
    case small, medium, large

    var title: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    var lyricScale: CGFloat {
        switch self {
        case .small: 0.85
        case .medium: 1
        case .large: 1.2
        }
    }

    var tableFont: Font {
        switch self {
        case .small: .system(size: 11)
        case .medium: MusicTypography.body
        case .large: .system(size: 15)
        }
    }

    var tableHeight: CGFloat {
        switch self {
        case .small: 19
        case .medium: 22
        case .large: 30
        }
    }
}

enum MusicStreamingQuality: Int, CaseIterable {
    case original = 0
    case compact = 128
    case balanced = 192
    case high = 256

    var title: String {
        self == .original ? "原始音频" : "MP3 · \(rawValue) kbps"
    }

    var maxBitRate: Int? { self == .original ? nil : rawValue }
}

struct PulseSettings: View {
    private enum Pane: Hashable { case general, playback, files, advanced }

    let library: Library
    @Bindable var playback: Playback

    @AppStorage("lyricsDisplaySize") private var lyricsSize = MusicDisplaySize.medium
    @AppStorage("showsLyricTranslations") private var showsLyricTranslations = true
    @AppStorage("showsLyricPronunciations") private var showsLyricPronunciations = false
    @AppStorage("songTableDisplaySize") private var tableSize = MusicDisplaySize.medium
    @AppStorage("showsStarRatingsByDefault") private var showsStarRatingsByDefault = false
    @AppStorage("immersiveShowsTotalTime") private var immersiveShowsTotalTime = false
    @AppStorage("miniPlayerShowsTotalTime") private var miniPlayerShowsTotalTime = true
    @AppStorage("miniPlayerStaysOnTop") private var miniPlayerStaysOnTop = false
    @LocalState private var connects = false
    @LocalState private var fileIssue: String?
    @LocalState private var notificationIssue: String?
    @LocalState private var requestingNotifications = false
    @LocalState private var pane = Pane.general

    var body: some View {
        TabView(selection: $pane) {
            Tab("通用", systemImage: "gearshape", value: Pane.general) {
                Form {
                    Section("音乐库") {
                        LabeledContent("Navidrome") {
                            Text(library.address).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Button(library.client == nil ? "连接音乐库…" : "服务器设置…") { connects = true }
                    }
                    Section("聆听历史") {
                        Toggle("使用聆听历史记录", isOn: $playback.recordsListeningHistory)
                        Text("关闭后，Pulse 将停止记录新的本地播放历史和向 Navidrome 提交播放记录。")
                            .font(MusicTypography.metadata)
                            .foregroundStyle(.secondary)
                    }
                    Section("显示") {
                        Toggle("显示星级评分", isOn: $showsStarRatingsByDefault)
                        sizePicker("歌词字号", selection: $lyricsSize)
                        Toggle("显示歌词翻译", isOn: $showsLyricTranslations)
                        Toggle("显示歌词发音", isOn: $showsLyricPronunciations)
                        sizePicker("列表大小", selection: $tableSize)
                    }
                    Section("通知") {
                        Toggle("歌曲更改时", isOn: Binding(
                            get: { playback.trackChangeNotifications },
                            set: { enabled in updateTrackChangeNotifications(enabled) }
                        ))
                        .disabled(requestingNotifications)
                        if let notificationIssue {
                            Text(notificationIssue)
                                .font(MusicTypography.metadata)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
            }
            Tab("播放", systemImage: "play.circle", value: Pane.playback) {
                playbackSettings
            }
            Tab("文件", systemImage: "folder", value: Pane.files) {
                Form {
                    Section("下载文件") {
                        if let client = library.client {
                            let location = OfflineAudio.accountFolder(using: client)
                            LabeledContent("媒体位置") {
                                Text(location.path)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                    .foregroundStyle(.secondary)
                                    .help(location.path)
                            }
                            Button("在 Finder 中显示…") { revealDownloads(location) }
                            Text("Pulse 为每个 Navidrome 账号分别保存下载文件。")
                                .font(MusicTypography.metadata)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("连接音乐库后可查看此账号的下载位置。")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
            }
            Tab("高级", systemImage: "gearshape.2", value: Pane.advanced) {
                Form {
                    Section("窗口") {
                        Toggle("在其他所有窗口前端显示迷你播放程序", isOn: $miniPlayerStaysOnTop)
                            .toggleStyle(.checkbox)
                    }
                }
                .formStyle(.grouped)
            }
        }
        .frame(width: pane == .playback ? 650 : 500, height: pane == .playback ? 420 : 360)
        .tint(.pulse)
        .sheet(isPresented: $connects) {
            ConnectionForm(library: library, playback: playback)
        }
        .alert("无法显示下载文件夹", isPresented: Binding(
            get: { fileIssue != nil }, set: { if !$0 { fileIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(fileIssue ?? "")
        }
    }

    private var playbackSettings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Toggle("歌曲过渡", isOn: $playback.crossfadeEnabled)
                        .toggleStyle(.checkbox)
                    VStack(alignment: .leading, spacing: 9) {
                        Text("下一首渐入时，上一首渐出。同一张专辑内连续播放或使用隔空播放时，歌曲按原顺序衔接。")
                            .font(MusicTypography.metadata)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Text("交叉淡化")
                            Slider(value: $playback.crossfadeSeconds, in: 1...12, step: 1) {
                                Text("交叉淡化时长")
                            }
                            .labelsHidden()
                            .frame(maxWidth: 182)
                            .accessibilityValue("\(Int(playback.crossfadeSeconds)) 秒")
                            Text("\(Int(playback.crossfadeSeconds)) 秒")
                                .monospacedDigit()
                                .frame(minWidth: 34, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                        .disabled(!playback.crossfadeEnabled)
                    }
                    .padding(.leading, 21)
                }
                .padding(.leading, 56)

                Divider()

                VStack(alignment: .leading, spacing: 7) {
                    Toggle("音量平衡", isOn: $playback.balancesTrackVolume)
                        .toggleStyle(.checkbox)
                    Text("根据曲库中的 ReplayGain 标签调整歌曲音量。")
                        .font(MusicTypography.metadata)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 21)
                }
                .padding(.leading, 56)

                Divider()

                VStack(alignment: .leading, spacing: 7) {
                    Text("音频质量").fontWeight(.semibold)
                    HStack(spacing: 9) {
                        Text("流播放：")
                            .frame(width: 68, alignment: .trailing)
                            .accessibilityHidden(true)
                        StreamingQualityPicker(selection: $playback.streamingQuality)
                            .frame(width: 300, height: 24)
                    }
                    .padding(.leading, -77)
                    Text("从下一首加载的歌曲起生效。已下载歌曲使用本地文件，MP3 转码由 Navidrome 提供。")
                        .font(MusicTypography.metadata)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 77)

                Divider()

                VStack(alignment: .leading, spacing: 9) {
                    Text("播放队列").fontWeight(.semibold)
                    Toggle("自动连播", isOn: Binding(
                        get: { playback.autoplayEnabled },
                        set: { if $0 != playback.autoplayEnabled { playback.toggleAutoplay() } }
                    ))
                    Text("进度时间").fontWeight(.semibold)
                    Toggle("沉浸播放器显示总时长", isOn: $immersiveShowsTotalTime)
                    Toggle("迷你播放器显示总时长", isOn: $miniPlayerShowsTotalTime)
                }
                .toggleStyle(.checkbox)
                .padding(.leading, 77)
            }
            .padding(.leading, 30)
            .padding(.trailing, 20)
            .padding(.top, 34)
            .padding(.bottom, 20)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func updateTrackChangeNotifications(_ enabled: Bool) {
        guard !requestingNotifications else { return }
        requestingNotifications = true
        notificationIssue = nil
        Task {
            defer { requestingNotifications = false }
            do {
                try await playback.setTrackChangeNotifications(enabled)
            } catch {
                notificationIssue = error.localizedDescription
            }
        }
    }

    private func revealDownloads(_ location: URL) {
        do {
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([location])
        } catch {
            fileIssue = error.localizedDescription
        }
    }

    private func sizePicker(_ title: String, selection: Binding<MusicDisplaySize>) -> some View {
        Picker(title, selection: selection) {
            ForEach(MusicDisplaySize.allCases, id: \.self) { size in
                Text(size.title).tag(size)
            }
        }
    }
}

private struct StreamingQualityPicker: NSViewRepresentable {
    @Binding var selection: MusicStreamingQuality

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        for quality in MusicStreamingQuality.allCases {
            button.addItem(withTitle: quality.title)
            button.lastItem?.tag = quality.rawValue
        }
        button.setAccessibilityLabel("流播放")
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        if button.selectedTag() != selection.rawValue {
            button.selectItem(withTag: selection.rawValue)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<MusicStreamingQuality>

        init(selection: Binding<MusicStreamingQuality>) {
            self.selection = selection
        }

        @objc func choose(_ button: NSPopUpButton) {
            guard let quality = MusicStreamingQuality(rawValue: button.selectedTag()) else { return }
            selection.wrappedValue = quality
        }
    }
}
