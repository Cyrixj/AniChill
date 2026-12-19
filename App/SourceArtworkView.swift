import SwiftUI
import ImageIO
import UIKit
import AniChillCore

struct SourceArtworkView: View {
    let address: String?
    let grant: VerifiedModuleGrant?
    @State private var picture: UIImage?
    var body: some View {
        Group {
            if let picture { Image(uiImage: picture).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 220).clipShape(RoundedRectangle(cornerRadius: 16)) }
        }.task(id: address) {
            picture = nil
            guard let address, let grant, ApprovedArtwork.allowed(address, grant: grant),
                  let data = try? await ApprovedArtwork.load(address, grant: grant), !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary) else { return }
            picture = UIImage(cgImage: thumbnail)
        }
    }
}
