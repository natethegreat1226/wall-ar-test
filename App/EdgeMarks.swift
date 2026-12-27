import RealityKit
import UIKit

/// The coloured dots along the page's sides in the developer view.
/// They are part of the 3D scene, so they stick to the page like the picture.
@MainActor
final class EdgeMarks {
    let entity = Entity()

    /// Every third of the places that EdgeFinder looks at gets a dot.
    private let places = Array(stride(from: 0, to: EdgeFinder.placesPerSide, by: 3))
    private var dots: [[ModelEntity]] = []

    private let matching = UnlitMaterial(color: .green)
    private let hidden = UnlitMaterial(color: .systemPink)
    private let outside = UnlitMaterial(color: .gray)

    init() {
        let mesh = MeshResource.generateSphere(radius: 0.0012)
        for _ in 0..<4 {
            let side = places.map { _ in ModelEntity(mesh: mesh, materials: [outside]) }
            for dot in side {
                entity.addChild(dot)
            }
            dots.append(side)
        }
        entity.isEnabled = false
    }

    func update(page: Page, sides: [EdgeFinder.Side]) {
        // The marks hang on the page, so its middle is their origin.
        let (x, y) = (page.width / 2, page.height / 2)
        let corners = [Vector(-x, y, 0), Vector(x, y, 0), Vector(x, -y, 0), Vector(-x, -y, 0)]

        for side in sides {
            let start = corners[side.index]
            let end = corners[(side.index + 1) % 4]
            for (dot, place) in zip(dots[side.index], places) {
                let share = 0.04 + 0.92 * Float(place) / Float(EdgeFinder.placesPerSide - 1)
                dot.position = start + (end - start) * share
                dot.model?.materials = [material(isVisible: side.isVisible[place])]
            }
        }
    }

    private func material(isVisible: Bool?) -> UnlitMaterial {
        switch isVisible {
        case .some(true): return matching
        case .some(false): return hidden
        case .none: return outside
        }
    }
}
