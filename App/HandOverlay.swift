import QuartzCore
import UIKit

/// The red mask in the developer view. It shows where the app sees a hand.
///
/// It lies on top of the camera view instead of in the 3D scene, because
/// everything in the scene disappears behind a hand.
@MainActor
final class HandOverlay {
    let layer = CALayer()

    init() {
        layer.anchorPoint = .zero
        layer.bounds = CGRect(x: 0, y: 0, width: HandMask.columns, height: HandMask.rows)
        layer.opacity = 0.5
        layer.isHidden = true
    }

    /// Red squares were found by Apple, orange ones by our own mask.
    func show(apple: [Bool]?, ours: [Bool]?) {
        var pixels: [UInt8] = []
        pixels.reserveCapacity(HandMask.columns * HandMask.rows * 4)
        for square in 0..<(HandMask.columns * HandMask.rows) {
            if apple?[square] == true {
                pixels += [255, 30, 30, 255]
            } else if ours?[square] == true {
                pixels += [255, 140, 0, 255]
            } else {
                pixels += [0, 0, 0, 0]
            }
        }
        withoutAnimation { layer.contents = image(from: pixels) }
    }

    /// Lays the mask over the page's four corners on the screen, clockwise from
    /// the top left. Nil hides it.
    func place(at corners: [CGPoint]?) {
        withoutAnimation {
            guard let corners, let map = FlatMap(
                width: Float(HandMask.columns), height: Float(HandMask.rows),
                corners: corners.map { Pixel(Float($0.x), Float($0.y)) }
            ) else {
                layer.isHidden = true
                return
            }
            var transform = CATransform3DIdentity
            transform.m11 = CGFloat(map.right.x)
            transform.m12 = CGFloat(map.right.y)
            transform.m14 = CGFloat(map.right.z)
            transform.m21 = CGFloat(map.down.x)
            transform.m22 = CGFloat(map.down.y)
            transform.m24 = CGFloat(map.down.z)
            transform.m41 = CGFloat(map.start.x)
            transform.m42 = CGFloat(map.start.y)
            layer.position = .zero
            layer.transform = transform
            layer.isHidden = false
        }
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func image(from pixels: [UInt8]) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: HandMask.columns, height: HandMask.rows,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: HandMask.columns * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
