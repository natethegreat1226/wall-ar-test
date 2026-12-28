import RealityKit
import UIKit

/// A yellow frame around the page, to see which sheet the app has found.
/// It's part of the 3D scene, so it sticks to the page like the picture.
@MainActor
final class PageOutline {
    let entity = Entity()

    private let bars: [ModelEntity]
    private let thickness: Float = 0.0016

    init() {
        let mesh = MeshResource.generateBox(size: 1)
        let yellow = UnlitMaterial(color: .systemYellow)
        bars = (0..<4).map { _ in ModelEntity(mesh: mesh, materials: [yellow]) }
        for bar in bars {
            entity.addChild(bar)
        }
        entity.isEnabled = false
    }

    /// The page's middle is the origin.
    func update(width: Float, height: Float) {
        let flat = thickness / 4
        for (bar, side) in zip(bars, [Float(1), -1, 1, -1]) {
            let isLevel = bar === bars[0] || bar === bars[1]
            bar.scale = isLevel
                ? [width + thickness, thickness, flat]
                : [thickness, height + thickness, flat]
            bar.position = isLevel ? [0, side * height / 2, 0] : [side * width / 2, 0, 0]
        }
    }
}
