import SwiftUI
import UniformTypeIdentifiers

private struct ImportPlaylistKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var importPlaylist: (() -> Void)? {
        get { self[ImportPlaylistKey.self] }
        set { self[ImportPlaylistKey.self] = newValue }
    }
}

struct PlaylistFilePresenter: ViewModifier {
    let client: Navidrome?
    let created: (MusicPlaylist?, Song?) -> Void
    @LocalState private var importing = false
    @LocalState private var preparingExport = false
    @LocalState private var exporting = false
    @LocalState private var exportDocument: PlaylistExport?
    @LocalState private var document: PlaylistImportFile?
    @LocalState private var issue: String?

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.importPlaylist, client == nil ? nil : { importing = true })
            .focusedSceneValue(\.exportLibrary, client == nil || preparingExport ? nil : { preparingExport = true })
            .task(id: preparingExport ? client?.sessionID : nil) {
                guard preparingExport, let client else { return }
                do {
                    let result = try await client.libraryExport()
                    try Task.checkCancellation()
                    exportDocument = result
                    preparingExport = false
                    exporting = true
                } catch {
                    if !Task.isCancelled {
                        preparingExport = false
                        issue = error.localizedDescription
                    }
                }
            }
            .onChange(of: client?.sessionID) { preparingExport = false }
            .overlay(alignment: .topTrailing) {
                if preparingExport {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在准备资料库…")
                        Button("取消") { preparingExport = false }
                            .buttonStyle(.plain)
                    }
                    .padding(10)
                    .glassEffect(.regular, in: Capsule())
                    .padding(16)
                }
            }
            .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .xml,
                          defaultFilename: "资料库") { result in
                if case .failure(let error) = result { issue = error.localizedDescription }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.xml]) { result in
                do { document = PlaylistImportFile(playlists: try PlaylistImport.read(url: result.get())) }
                catch { issue = error.localizedDescription }
            }
            .sheet(item: $document) { document in
                if let client { PlaylistImportChooser(file: document, client: client, created: created) }
            }
            .alert("无法完成资料库操作", isPresented: Binding(
                get: { issue != nil }, set: { if !$0 { issue = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
    }
}

private struct PlaylistImportFile: Identifiable {
    let id = UUID()
    let playlists: [PlaylistImport]
}

private struct PlaylistImportChooser: View {
    let file: PlaylistImportFile
    let client: Navidrome
    let created: (MusicPlaylist?, Song?) -> Void

    @Environment(\.dismiss) private var dismiss
    @LocalState private var selected: PlaylistImport?

    var body: some View {
        if let playlist = selected ?? (file.playlists.count == 1 ? file.playlists.first : nil) {
            PlaylistImportSheet(document: playlist, client: client, created: created)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Text("选择要导入的播放列表").font(MusicTypography.detailTitle)
                List(file.playlists) { playlist in
                    Button {
                        selected = playlist
                    } label: {
                        HStack {
                            Text(playlist.name)
                            Spacer()
                            Text("\(playlist.count) 首歌曲").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(22)
            .frame(width: 430, height: 300)
        }
    }
}

struct PlaylistImport: Identifiable, Sendable {
    let id = UUID()
    let name: String
    private let tracks: [String: Track]
    private let order: [String]

    private struct Track: Sendable {
        let id: String?
        let title: String
        let artist: String?
        let album: String?

        func resolve(using client: Navidrome) async throws -> Song? {
            if let id, !id.isEmpty,
               let song = try? await client.song(id: id), song.id == id { return song }
            try Task.checkCancellation()
            guard !title.isEmpty else { return nil }
            let results = try await client.search(title).song ?? []
            var seen = Set<String>()
            let matches = results.filter { song in
                equal(song.title, title) &&
                    (artist.map { equal(song.artist, $0) } ?? true) &&
                    (album.map { equal(song.album, $0) } ?? true) &&
                    seen.insert(song.id).inserted
            }
            return matches.count == 1 ? matches.first : nil
        }

        private func equal(_ actual: String?, _ expected: String) -> Bool {
            actual?.trimmingCharacters(in: .whitespacesAndNewlines)
                .compare(expected.trimmingCharacters(in: .whitespacesAndNewlines),
                         options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    var count: Int { order.count }

    static func read(url: URL) throws -> [PlaylistImport] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let root = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let lists = root["Playlists"] as? [[String: Any]] else {
            throw PulseError(message: "请选择音乐导出的播放列表 XML 文件。")
        }
        let dataTracks = root["Tracks"] as? [String: [String: Any]] ?? [:]
        let tracks = dataTracks.mapValues { track in
            Track(id: track["Navidrome ID"] as? String, title: track["Name"] as? String ?? "",
                  artist: track["Artist"] as? String, album: track["Album"] as? String)
        }
        let playlists = try lists.filter { $0["Folder"] as? Bool != true }.map { list in
            try PlaylistImport(list: list, tracks: tracks)
        }
        guard !playlists.isEmpty else {
            throw PulseError(message: "这个 XML 文件没有可导入的播放列表。")
        }
        return playlists
    }

    private init(list: [String: Any], tracks: [String: Track]) throws {
        guard let name = list["Name"] as? String, !name.isEmpty else {
            throw PulseError(message: "XML 文件中的播放列表名称无效。")
        }
        let rawItems = list["Playlist Items"] ?? []
        guard let items = rawItems as? [[String: Any]] else {
            throw PulseError(message: "XML 文件中的播放列表条目无效。")
        }
        let ids = items.compactMap { ($0["Track ID"] as? Int).map(String.init) }
        guard ids.count == items.count else {
            throw PulseError(message: "XML 文件中的曲目标识无效。")
        }
        self.name = name
        order = ids
        self.tracks = tracks
    }

    func resolve(using client: Navidrome) async throws -> [Song] {
        var seen = Set<String>()
        let unique = order.filter { seen.insert($0).inserted }
        var matches: [String: Song] = [:]
        for offset in stride(from: 0, to: unique.count, by: 6) {
            try Task.checkCancellation()
            let batch = unique[offset..<min(offset + 6, unique.count)]
            try await withThrowingTaskGroup(of: (String, Song?).self) { group in
                for id in batch {
                    guard let track = tracks[id] else { continue }
                    group.addTask { (id, try await track.resolve(using: client)) }
                }
                for try await (id, song) in group { matches[id] = song }
            }
        }
        return order.compactMap { matches[$0] }
    }
}

struct PlaylistImportSheet: View {
    let document: PlaylistImport
    let client: Navidrome
    let created: (MusicPlaylist?, Song?) -> Void

    @Environment(\.dismiss) private var dismiss
    @LocalState private var matches: [Song]?
    @LocalState private var issue: String?
    @LocalState private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("导入播放列表").font(MusicTypography.detailTitle)
            Text(document.name).font(MusicTypography.sectionTitle)
            if let matches {
                Text("已匹配 \(matches.count) / \(document.count) 首歌曲")
                if matches.count < document.count {
                    Text("未匹配或存在多个候选的曲目将跳过。").foregroundStyle(.secondary)
                }
            } else if issue == nil {
                ProgressView("正在匹配曲库…").controlSize(.small)
            }
            if let issue { Text(issue).foregroundStyle(Color.pulse) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("导入") {
                    guard let matches else { return }
                    Task { await save(matches) }
                }
                .buttonStyle(.glassProminent)
                .disabled(matches == nil || (matches?.isEmpty == true && document.count > 0))
            }
        }
        .padding(22)
        .frame(width: 410)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task {
            do {
                let found = try await document.resolve(using: client)
                if !Task.isCancelled { matches = found }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func save(_ songs: [Song]) async {
        guard !saving else { return }
        saving = true
        issue = nil
        defer { saving = false }
        do {
            let playlist = try await client.createPlaylist(name: document.name, songs: songs)
            created(playlist, songs.first)
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}
