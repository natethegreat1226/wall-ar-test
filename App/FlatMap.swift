import Foundation

/// Maps a flat rectangle to four points on the screen, in perspective.
/// A place (x, y) goes to (right * x + down * y + start), divided by its z.
struct FlatMap {
    let right: Vector
    let down: Vector
    let start: Vector

    /// - Parameter corners: clockwise from the top left. Nil if they don't
    ///   make a proper shape.
    init?(width: Float, height: Float, corners: [Pixel]) {
        guard corners.count == 4, corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }

        let (a, b, c, d) = (corners[0], corners[1], corners[2], corners[3])
        let (one, two, sum) = (b - c, d - c, a - b + c - d)
        let determinant = one.x * two.y - two.x * one.y
        guard abs(determinant) > 1 else { return nil }

        let g = (sum.x * two.y - two.x * sum.y) / determinant
        let h = (one.x * sum.y - sum.x * one.y) / determinant
        // Otherwise a corner is behind the viewer.
        guard 1 + g > 0.01, 1 + h > 0.01, 1 + g + h > 0.01 else { return nil }

        right = Vector(b.x - a.x + g * b.x, b.y - a.y + g * b.y, g) / width
        down = Vector(d.x - a.x + h * d.x, d.y - a.y + h * d.y, h) / height
        start = Vector(a.x, a.y, 1)
    }

    func place(x: Float, y: Float) -> Pixel {
        let result = right * x + down * y + start
        return Pixel(result.x, result.y) / result.z
    }
}
