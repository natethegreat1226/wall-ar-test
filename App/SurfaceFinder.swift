import ARKit
import RealityKit

/// Asks ARKit which wall or table is in the middle of the screen.
@MainActor
struct SurfaceFinder {
    /// How well ARKit knows a surface.
    enum Quality: String {
        /// ARKit has measured this part of the surface.
        case measured
        /// ARKit is guessing from a few points nearby.
        case guessed
        /// A measured surface, continued past the part ARKit has seen.
        case extended
        case nothing
    }

    struct Surface {
        /// How a picture would sit there.
        var pose: PicturePose
        var quality: Quality
    }

    let arView: ARView

    /// The middle of the screen, also while the view is enlarged and moved.
    var crosshair: CGPoint {
        guard let screen = arView.superview else { return CGPoint(x: arView.bounds.midX, y: arView.bounds.midY) }
        return arView.convert(CGPoint(x: screen.bounds.midX, y: screen.bounds.midY), from: screen)
    }

    /// - Parameter guess: whether to guess walls or tables where ARKit hasn't
    ///   measured anything yet.
    func surface(guessing guess: ARRaycastQuery.TargetAlignment) -> Surface? {
        guard !arView.bounds.isEmpty, let frame = arView.session.currentFrame else { return nil }

        // Best first: a surface ARKit has measured, then its quick guess, then
        // the endless version of a surface it has only seen part of.
        let attempts: [(ARRaycastQuery.Target, ARRaycastQuery.TargetAlignment, Quality)] = [
            (.existingPlaneGeometry, .any, .measured),
            (.estimatedPlane, guess, .guessed),
            (.existingPlaneInfinite, guess, .extended),
        ]
        for (allowing, alignment, quality) in attempts {
            let results = arView.raycast(from: crosshair, allowing: allowing, alignment: alignment)
            guard let hit = results.first?.worldTransform else { continue }

            // The camera's place, turned to match an upright phone.
            let camera = frame.camera.viewMatrix(for: .portrait).inverse
            let pose = PicturePose(
                surfacePoint: hit.position,
                surfaceNormal: hit.yAxis,
                cameraPosition: camera.position,
                cameraUp: camera.yAxis
            )
            return Surface(pose: pose, quality: quality)
        }
        return nil
    }

    /// The table that ARKit has measured on the line of sight to a place in the room.
    func measuredTable(behind place: Vector, seenFrom viewer: Vector) -> simd_float4x4? {
        let query = ARRaycastQuery(
            origin: viewer,
            direction: normalized(place - viewer),
            allowing: .existingPlaneGeometry,
            alignment: .horizontal
        )
        return arView.session.raycast(query).first?.worldTransform
    }

    /// Looks for a measured wall right behind a picture that was placed on a
    /// guess. The line of sight from where the person stood is kept, so the
    /// picture doesn't jump sideways for them.
    func measuredWall(near pose: PicturePose, seenFrom viewer: Vector) -> PicturePose? {
        let query = ARRaycastQuery(
            origin: viewer,
            direction: normalized(pose.center - viewer),
            allowing: .existingPlaneGeometry,
            alignment: .vertical
        )
        for result in arView.session.raycast(query) {
            let wall = PicturePose(
                surfacePoint: result.worldTransform.position,
                surfaceNormal: result.worldTransform.yAxis,
                cameraPosition: viewer,
                cameraUp: Vector(0, 1, 0)
            )
            // Another wall further back or around the corner doesn't count.
            let isSameWall = length(wall.center - pose.center) < 0.4 && dot(wall.normal, pose.normal) > 0.8
            if isSameWall { return wall }
        }
        return nil
    }
}
