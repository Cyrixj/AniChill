import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Knows for certain when the last finger leaves the screen.
///
/// SwiftUI's drag can miss its own end when a double tap is recognized at the same moment,
/// which left the speed doubled until the next touch. This only listens and never takes a touch.
final class LiftWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var lifted: () -> Void = {}
    private var fingers: Set<ObjectIdentifier> = []

    /// Without a window there is nothing to go by, so every finger counts.
    var isTouched: Bool { view == nil || !fingers.isEmpty }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { fingers.formUnion(touches.map(ObjectIdentifier.init)) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { left(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { left(touches) }

    private func left(_ touches: Set<UITouch>) {
        fingers.subtract(touches.map(ObjectIdentifier.init))
        guard fingers.isEmpty else { return }
        state = .failed
        lifted()
    }

    override func reset() {
        super.reset()
        fingers = []
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Listens on the window for as long as the view behind the picture is there.
struct LiftWatch: UIViewRepresentable {
    let watcher: LiftWatcher
    let lifted: () -> Void

    final class Anchor: UIView {
        var watcher: LiftWatcher?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let watcher else { return }
            watcher.view?.removeGestureRecognizer(watcher)
            window?.addGestureRecognizer(watcher)
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        anchor.watcher = watcher
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) { watcher.lifted = lifted }
}
