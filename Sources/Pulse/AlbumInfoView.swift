import SwiftUI

struct AlbumInfoView: View {
    let album: Album
    let client: Navidrome

    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library
    @LocalState private var detail: Album?
    @LocalState private var issue: String?
    @LocalState private var favoriteIssue: String?
    @LocalState private var tab = Tab.details

    private enum Tab: String, CaseIterable {
        case details = "详细信息"
        case artwork = "插图"
        case sorting = "分类"
    }

    private var item: Album { detail ?? album }
    private var tracks: [Song] { item.song ?? [] }
    private var artworkID: String? { item.coverArt ?? album.coverArt }
    private var duration: String? {
        let durations = tracks.compactMap(\.duration)
        guard !durations.isEmpty, durations.count == tracks.count else { return nil }
        return clockText(Double(durations.reduce(0, +)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Artwork(client: client, id: artworkID, size: 90, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.artist ?? "未知艺人").font(MusicTypography.detailTitle).lineLimit(2)
                    Text(item.name).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                let favorite = library.isAlbumFavorite(item)
                Button(favorite ? "取消喜爱专辑" : "喜爱专辑", systemImage: favorite ? "star.fill" : "star") {
                    let album = item
                    Task {
                        do { try await library.toggleAlbumFavorite(album, using: client) }
                        catch { favoriteIssue = error.localizedDescription }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(Color.pulse)
                .frame(width: 36, height: 36)
                .disabled(library.albumFavoritesSaving.contains(item.id))
            }
            .padding(12)
            .background(.regularMaterial)
            Picker("专辑信息", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 360)
            .padding(.vertical, 12)

            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 24)
            }
            .frame(height: 330)

            HStack {
                if let issue { Text(issue).font(MusicTypography.metadata).foregroundStyle(.secondary) }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(18)
        }
        .frame(width: 584)
        .alert("无法更新喜爱专辑", isPresented: Binding(
            get: { favoriteIssue != nil }, set: { if !$0 { favoriteIssue = nil } }
        )) {
            Button("好", role: .cancel) { favoriteIssue = nil }
        } message: {
            Text(favoriteIssue ?? "")
        }
        .task(id: album.id) {
            guard album.song == nil else { return }
            do {
                let loaded = try await client.album(id: album.id)
                try Task.checkCancellation()
                detail = loaded
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .details:
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                field("艺人", item.artist)
                field("专辑", item.name)
                field("专辑艺人", commonValue(tracks.compactMap(\.displayAlbumArtist)))
                field("作曲者", commonValue(tracks.compactMap(\.displayComposer)))
                field("类型", item.genre ?? commonValue(tracks.compactMap(\.genre)))
                field("年份", item.year.map(String.init))
                field("音轨", item.song.map { String($0.count) })
                field("光盘编号", commonValue(tracks.compactMap(\.discNumber).map(String.init)))
                field("时长", duration)
                field("评分", item.userRating.flatMap { $0 > 0 ? "\($0) / 5" : nil })
            }
        case .artwork:
            if let artworkID {
                Artwork(client: client, id: artworkID, size: 260, cornerRadius: 8)
                    .frame(maxWidth: .infinity)
            } else {
                ContentUnavailableView("暂无插图", systemImage: "photo")
            }
        case .sorting:
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                field("专辑", item.name)
                field("专辑排序", item.sortName)
                field("艺人", item.artist)
                field("专辑艺人", commonValue(tracks.compactMap(\.displayAlbumArtist)))
                field("作曲者", commonValue(tracks.compactMap(\.displayComposer)))
            }
        }
    }

    private func field(_ title: String, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value.flatMap { $0.isEmpty ? nil : $0 } ?? "—")
                .textSelection(.enabled)
        }
        .font(MusicTypography.body)
    }

    private func commonValue(_ values: [String]) -> String? {
        let distinct = Set(values.filter { !$0.isEmpty })
        return distinct.count > 1 ? "混合" : distinct.first
    }
}
