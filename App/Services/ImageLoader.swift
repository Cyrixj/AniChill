import ImageIO
import SwiftUI
import UIKit

/// Loads artwork at the size it is shown, shares duplicate requests and keeps
/// a bounded memory cache over a disk cache.
actor ImageLoader {
    static let shared = ImageLoader()

    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private static let disk = URLCache(memoryCapacity: 8 << 20, diskCapacity: 400 << 20, directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Artwork"))

    init() {
        memory.totalCostLimit = 120 << 20
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = Self.disk
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    func image(_ url: URL, maxPixels: CGFloat) async -> UIImage? {
        // Sizes are rounded so neighbouring layouts share an entry.
        let pixels = max(120, (maxPixels / 160).rounded(.up) * 160)
        let key = "\(Int(pixels))|\(url.absoluteString)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let task = running[key] { return await task.value }
        let session = self.session
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
            return Self.decode(data, pixels)
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image { memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4)) }
        return image
    }

    private static func decode(_ data: Data, _ pixels: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    static var diskUsage: Int { disk.currentDiskUsage }

    func clear() {
        memory.removeAllObjects()
        Self.disk.removeAllCachedResponses()
    }
}

/// Remote artwork that fades in over a skeleton.
struct Artwork: View {
    let address: String?
    var symbol = "film"
    @State private var image: UIImage?
    @State private var failed = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Theme.raised
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        .transition(.opacity)
                } else if failed || address == nil {
                    Image(systemName: symbol).font(.title2).foregroundStyle(Theme.faint)
                } else {
                    Shimmer()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .task(id: address) { await load(proxy.size) }
        }
        .accessibilityHidden(true)
    }

    private func load(_ size: CGSize) async {
        guard let address, let url = URL(string: address) else {
            image = nil
            failed = true
            return
        }
        failed = false
        let loaded = await ImageLoader.shared.image(url, maxPixels: max(size.width, size.height) * scale)
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            image = loaded
            failed = loaded == nil
        }
    }
}
