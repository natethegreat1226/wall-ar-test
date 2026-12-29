import UIKit

/// Turns finger movements on the camera view into changes of the picture:
/// one finger moves it, two fingers resize and turn it. While the view is
/// enlarged, the session moves the view instead.
@MainActor
final class TouchHandler: NSObject, UIGestureRecognizerDelegate {
    var onMove: (_ from: CGPoint, _ to: CGPoint) -> Void = { _, _ in }
    var onZoom: (_ factor: Float, _ around: CGPoint) -> Void = { _, _ in }
    var onRotate: (_ angle: Float) -> Void = { _ in }

    private var lastPoint = CGPoint.zero

    func install(on view: UIView) {
        let move = UIPanGestureRecognizer(target: self, action: #selector(move(_:)))
        move.maximumNumberOfTouches = 1
        let zoom = UIPinchGestureRecognizer(target: self, action: #selector(zoom(_:)))
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(rotate(_:)))

        for gesture in [move, zoom, rotate] {
            gesture.delegate = self
            view.addGestureRecognizer(gesture)
        }
    }

    @objc private func move(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: gesture.view)
        if gesture.state == .changed {
            onMove(lastPoint, point)
        }
        // Asked again, because the view may have moved along.
        lastPoint = gesture.location(in: gesture.view)
    }

    @objc private func zoom(_ gesture: UIPinchGestureRecognizer) {
        onZoom(Float(gesture.scale), gesture.location(in: gesture.view))
        gesture.scale = 1
    }

    @objc private func rotate(_ gesture: UIRotationGestureRecognizer) {
        // The screen counts clockwise and the picture counter-clockwise.
        onRotate(Float(-gesture.rotation))
        gesture.rotation = 0
    }

    /// Resizing and turning work at the same time.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
