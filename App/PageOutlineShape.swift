import Foundation

/// How the paper's real outline differs from a perfect rectangle.
///
/// Paper curls, so its edge isn't quite where a flat sheet would have it. A
/// rectangle can't fit such an outline, and which part of it fits best changes
/// when a hand covers another part. The picture would wander with the hand. So
/// every place on the edge remembers where it was, and only a movement that the
/// places have in common moves the page.
struct PageOutlineShape {
    /// For the 40 places on every side: how far outside the rectangle, in metres.
    private(set) var offsets = [[Float]](
        repeating: [Float](repeating: 0, count: EdgeFinder.placesPerSide), count: 4
    )
    /// Where a place seems to be instead, and how many looks in a row said so.
    private var newOffsets = [[(value: Float, count: Int)]](
        repeating: [(value: Float, count: Int)](repeating: (0, 0), count: EdgeFinder.placesPerSide), count: 4
    )
    /// Where the camera was, as seen from the page.
    private var view: Vector?

    private enum Limits {
        /// A step this close to the known place is the same edge, in metres.
        static let sameEdge: Float = 0.0012
        static let learningSpeed: Float = 0.04
        /// Paper doesn't curl more than this.
        static let mostCurl: Float = 0.010
        /// A new place must be seen this often, always within this distance.
        static let looksToBelieve = 15
        static let steadiness: Float = 0.0006
        /// From one place to the next, paper bends only a little.
        static let mostBend: Float = 0.0012
        /// Seen from elsewhere, a lifted edge is somewhere else.
        static let mostTurn: Float = 4 * .pi / 180
        static let mostApproach: Float = 0.08
    }

    init() {}

    /// A shape that's known already.
    init(offsets: [[Float]]) { self.offsets = offsets }

    /// Forgets the shape when the camera has moved too far.
    mutating func adapt(to page: Page, camera: CameraView) {
        let from = camera.position - page.pose.center
        let now = Vector(dot(from, page.pose.right), dot(from, page.pose.up), dot(from, page.pose.normal))
        if let view, dot(normalized(view), normalized(now)) > cos(Limits.mostTurn),
           abs(length(now) / length(view) - 1) < Limits.mostApproach { return }
        self = PageOutlineShape()
        view = now
    }

    /// Learns from edges that fit the page as it was placed just now.
    mutating func learn(_ sides: [EdgeFinder.Side], of page: Page, camera: CameraView) {
        let corners = page.corners.compactMap(camera.pixel)
        guard corners.count == 4 else { return }
        let middle = corners.reduce(Pixel.zero, +) / 4
        let pixelsPerMetre = camera.pixelsPerMetre(at: page.pose.center)

        for side in sides where side.isGood {
            let start = corners[side.index]
            let along = corners[(side.index + 1) % 4] - start
            var outward = Pixel(along.y, -along.x) / (along * along).sum().squareRoot()
            if ((middle - start) * outward).sum() > 0 { outward = -outward }

            var seen = [[Float]](repeating: [], count: EdgeFinder.placesPerSide)
            for step in side.steps {
                seen[step.place].append(((step.pixel - start) * outward).sum() / pixelsPerMetre)
            }
            let old = offsets[side.index]
            for place in seen.indices {
                guard let nearest = seen[place].min(by: { abs($0 - old[place]) < abs($1 - old[place]) }) else { continue }
                if abs(nearest - old[place]) < Limits.sameEdge {
                    offsets[side.index][place] += (nearest - old[place]) * Limits.learningSpeed
                    newOffsets[side.index][place].count = 0
                    continue
                }
                guard abs(nearest) < Limits.mostCurl else { continue }
                var new = newOffsets[side.index][place]
                if new.count > 0, abs(new.value - nearest) < Limits.steadiness {
                    new.value += (nearest - new.value) / Float(new.count + 1)
                    new.count += 1
                } else {
                    new = (nearest, 1)
                }
                // Only next to a place that's known to be nearly there too.
                let isConnected = [place - 1, place + 1].contains {
                    old.indices.contains($0) && abs(old[$0] - new.value) < Limits.mostBend
                }
                if new.count >= Limits.looksToBelieve, isConnected {
                    offsets[side.index][place] = new.value
                    new.count = 0
                }
                newOffsets[side.index][place] = new
            }
        }
    }
}
