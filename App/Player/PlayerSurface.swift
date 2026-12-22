import AVFoundation
import SwiftUI
import UIKit

/// Hosts the video layer. The controller owns it, so picture in picture keeps
/// running after the player screen closes.
final class PlayerSurfaceView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

struct PlayerSurface: UIViewRepresentable {
    let view: PlayerSurfaceView

    final class Container: UIView {}

    func makeUIView(context: Context) -> Container {
        let container = Container()
        container.backgroundColor = .black
        attach(to: container)
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        if view.superview !== container { attach(to: container) }
    }

    private func attach(to container: Container) {
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
    }
}
