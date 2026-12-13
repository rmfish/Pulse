import AppKit
import Foundation
import Observation

@MainActor @Observable
private final class ArtworkRevisions {
    var values: [String: UUID] = [:]
}

@MainActor
enum ArtworkImages {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 180
        return cache
    }()

    private static let revisions = ArtworkRevisions()

    private static func scope(id: String, using client: Navidrome) -> String {
        "\(client.sessionID)/\(id)"
    }

    static func cacheKey(id: String, size: Int, using client: Navidrome) -> String {
        let scope = scope(id: id, using: client)
        return "\(scope)/\(size)/\(revisions.values[scope]?.uuidString ?? "")"
    }

    static func invalidate(id: String, using client: Navidrome) {
        revisions.values[scope(id: id, using: client)] = UUID()
    }

    static func pixelEdge(of image: NSImage) -> Int {
        image.representations.map { min($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0
    }

    static func load(id: String, size: Int, using client: Navidrome, persistRefresh: Bool = false) async -> NSImage? {
        let key = cacheKey(id: id, size: size, using: client)
        let invalidated = revisions.values[scope(id: id, using: client)] != nil
        if !persistRefresh, let cached = cache.object(forKey: key as NSString) { return cached }
        let localImage: NSImage? = if !persistRefresh, !invalidated,
                                      let data = OfflineAudio.artworkData(id: id, using: client) {
            NSImage(data: data)
        } else {
            nil
        }
        if let localImage, size <= 448 || pixelEdge(of: localImage) >= size {
            cache.setObject(localImage, forKey: key as NSString)
            return localImage
        }

        guard let url = client.artwork(id: id, size: size) else { return localImage }
        let reload = invalidated || persistRefresh
        let request = URLRequest(url: url, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy,
                                 timeoutInterval: persistRefresh ? 5 : 20)
        let response = try? await URLSession.shared.data(for: request)
        guard !Task.isCancelled, key == cacheKey(id: id, size: size, using: client) else { return nil }
        guard let (data, response) = response,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = NSImage(data: data) else { return localImage }
        if persistRefresh {
            OfflineAudio.saveArtwork(data, id: id, using: client)
        } else if invalidated && size >= 448 {
            OfflineAudio.replaceCachedArtwork(data, id: id, using: client)
        } else if size > 448, localImage != nil {
            OfflineAudio.upgradeCachedArtwork(data, id: id, using: client)
        }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}
