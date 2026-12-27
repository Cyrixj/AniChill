import CoreImage
import ImageIO
import SwiftUI
import UIKit

/// Loads artwork at the size it is shown, shares duplicate requests and keeps
/// a bounded memory cache over a disk cache.
actor ImageLoader {
    static let shared = ImageLoader()

    /// NSCache guards itself, so views can look in it without waiting.
    nonisolated(unsafe) private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private static let disk = URLCache(memoryCapacity: 8 << 20, diskCapacity: 400 << 20, directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Artwork"))

    init() {
        memory.totalCostLimit = 180 << 20
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = Self.disk
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    // Sizes are rounded so neighbouring layouts share an entry.
    private nonisolated static func bucket(_ pixels: CGFloat) -> CGFloat { max(160, (pixels / 160).rounded(.up) * 160) }

    /// A copy that is already in memory: the right size, or the nearest other one to show meanwhile.
    nonisolated func ready(_ address: String, maxPixels: CGFloat) -> (image: UIImage, isExact: Bool)? {
        let wanted = Int(Self.bucket(maxPixels))
        func hit(_ pixels: Int) -> UIImage? { memory.object(forKey: "\(pixels)|\(address)" as NSString) }
        if let exact = hit(wanted) { return (exact, true) }
        for step in 1...16 {
            if let larger = hit(wanted + step * 160) { return (larger, true) }
            if wanted - step * 160 >= 160, let smaller = hit(wanted - step * 160) { return (smaller, false) }
        }
        return nil
    }

    func image(_ url: URL, maxPixels: CGFloat) async -> UIImage? {
        let pixels = Self.bucket(maxPixels)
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

    private static let painter = CIContext(options: [.cacheIntermediates: false])
    private let washes = NSCache<NSString, UIImage>()

    /// A small, heavily blurred copy for page backgrounds.
    func ambient(_ url: URL) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let hit = washes.object(forKey: key) { return hit }
        guard let source = await image(url, maxPixels: 160)?.cgImage else { return nil }
        let picture = CIImage(cgImage: source)
        let blurred = picture.clampedToExtent().applyingGaussianBlur(sigma: 16).cropped(to: picture.extent)
        guard let result = Self.painter.createCGImage(blurred, from: picture.extent) else { return nil }
        let wash = UIImage(cgImage: result)
        washes.setObject(wash, forKey: key)
        return wash
    }

    /// The picture's strongest colour as "#rrggbb", or nil for a grey one.
    func accent(_ url: URL) async -> String? {
        guard let image = await image(url, maxPixels: 160)?.cgImage else { return nil }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[index]), g = Double(pixels[index + 1]), b = Double(pixels[index + 2])
            // Vivid pixels count for more than grey ones.
            let share = pow((max(r, g, b) - min(r, g, b)) / 255, 2)
            red += r * share; green += g * share; blue += b * share; weight += share
        }
        guard weight > 0.8 else { return nil }
        return String(format: "#%02x%02x%02x", Int(red / weight), Int(green / weight), Int(blue / weight))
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
            .onAppear { if image == nil { image = standIn(proxy.size)?.image } }
            .task(id: address) { await load(proxy.size) }
        }
        .accessibilityHidden(true)
    }

    /// Shown at once, so nothing blinks when a picture has been on screen before.
    private func standIn(_ size: CGSize) -> (image: UIImage, isExact: Bool)? {
        address.flatMap { ImageLoader.shared.ready($0, maxPixels: max(size.width, size.height) * scale) }
    }

    private func load(_ size: CGSize) async {
        guard let address, let url = URL(string: address) else {
            image = nil
            failed = true
            return
        }
        failed = false
        if let near = standIn(size) {
            image = near.image
            if near.isExact { return }
        }
        let loaded = await ImageLoader.shared.image(url, maxPixels: max(size.width, size.height) * scale)
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            image = loaded ?? image
            failed = image == nil
        }
    }
}
