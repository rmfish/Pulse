import SwiftUI

struct StreamURLSheet: View {
    let playback: Playback

    @Environment(\.dismiss) private var dismiss
    @LocalState private var address = ""
    @LocalState private var invalidAddress = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("打开流 URL").font(MusicTypography.detailTitle)
            TextField("输入网络音频地址", text: $address)
                .reservesPlaybackKeys()
                .textFieldStyle(.roundedBorder)
                .onChange(of: address) { invalidAddress = false }
            if invalidAddress {
                Text("请输入有效的 HTTP 或 HTTPS 地址。").foregroundStyle(Color.pulse)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("打开", action: open)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 430)
    }

    private func open() {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = RadioStation(id: UUID().uuidString, name: URL(string: trimmed)?.host ?? "网络音频",
                                  streamUrl: trimmed)
        guard source.streamURL != nil else {
            invalidAddress = true
            return
        }
        playback.playRadio(source, direct: true)
        dismiss()
    }
}
