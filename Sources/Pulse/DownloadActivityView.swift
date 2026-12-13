import SwiftUI

struct DownloadActivityView: View {
    let library: Library

    var body: some View {
        VStack(spacing: 0) {
            let songs = library.downloadActivity
            if songs.isEmpty {
                Text("没有要显示的活动")
                    .font(MusicTypography.sectionTitle)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Text("下载").font(MusicTypography.sectionTitle)
                    Spacer()
                    Button("停止所有下载", action: library.stopDownloads)
                        .buttonStyle(.glass)
                }
                .padding(14)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(songs) { song in
                            activityRow(song)
                            Divider().padding(.leading, 54)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
        .frame(width: 380)
        .frame(minHeight: 320, idealHeight: 846, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .tint(.pulse)
    }

    private func activityRow(_ song: Song) -> some View {
        let running = library.currentDownload?.id == song.id
        return HStack(spacing: 10) {
            Artwork(client: library.client, id: song.coverArt, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(MusicTypography.itemTitle).lineLimit(1)
                Text(running ? "正在下载" : "等待下载")
                    .font(MusicTypography.metadata).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if running { ProgressView().controlSize(.small) }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}
