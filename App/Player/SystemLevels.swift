import AVFoundation
import MediaPlayer
import UIKit

/// The phone's own volume and screen brightness.
@MainActor
final class SystemLevels {
    enum Kind { case volume, brightness }

    /// Told when the side buttons change the volume.
    var onVolumeButton: ((Double) -> Void)?
    /// While it is on screen iOS leaves its own volume display out. It is also
    /// the only public way for an app to set the system volume.
    private let volumeView = MPVolumeView(frame: CGRect(x: -3000, y: -3000, width: 120, height: 40))
    private var observer: NSKeyValueObservation?
    private var lastSet = Date.distantPast
    private weak var host: UIView?

    func attach(to view: UIView) {
        host = view
        volumeView.isUserInteractionEnabled = false
        volumeView.isAccessibilityElement = false
        volumeView.accessibilityElementsHidden = true
        view.addSubview(volumeView)
        observer = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            Task { @MainActor in
                guard let self, Date().timeIntervalSince(self.lastSet) > 0.6 else { return }
                self.onVolumeButton?(Double(value))
            }
        }
    }

    func detach() {
        observer = nil
        volumeView.removeFromSuperview()
    }

    func value(_ kind: Kind) -> Double {
        switch kind {
        case .volume: return Double(AVAudioSession.sharedInstance().outputVolume)
        case .brightness: return Double(host?.window?.screen.brightness ?? 0.5)
        }
    }

    func set(_ kind: Kind, to value: Double) {
        switch kind {
        case .volume:
            lastSet = Date()
            volumeView.subviews.compactMap { $0 as? UISlider }.first?.value = Float(value)
        case .brightness: host?.window?.screen.brightness = CGFloat(value)
        }
    }
}
