/// Helps the tests that use a recording.
extension CameraView {
    /// Makes a camera that draws the page exactly at four known pixels.
    ///
    /// It is only right for points on the page itself, because a recording's
    /// lens isn't known well enough to rebuild the real camera. The page must
    /// lie flat at the origin, facing along the third direction.
    init(drawing page: Page, at pixels: [Pixel], focalLength: Float, opticalCenter: Pixel) {
        let m = Self.homography(from: page, to: pixels.map { ($0 - opticalCenter) / focalLength })
        func column(_ i: Int) -> Vector { Vector(m[i], m[3 + i], m[6 + i]) }

        let scale = 2 / (length(column(0)) + length(column(1)))
        let (x, y, shift) = (column(0) * scale, column(1) * scale, column(2) * scale)
        let z = cross(x, y)

        // The camera's position is where x, y and z times it cancel the shift out.
        let size = dot(z, z)
        let position = -Vector(
            dot(shift, cross(y, z)),
            dot(shift, cross(z, x)),
            dot(shift, z)
        ) / size
        self.init(
            position: position,
            right: Vector(x.x, y.x, z.x),
            down: Vector(x.y, y.y, z.y),
            forward: Vector(x.z, y.z, z.z),
            focalLength: Pixel(focalLength, focalLength),
            opticalCenter: opticalCenter
        )
    }

    /// The 3 x 3 matrix that maps the flat page to four points.
    private static func homography(from page: Page, to points: [Pixel]) -> [Float] {
        var rows: [[Double]] = []
        for (corner, point) in zip(page.corners, points) {
            let (x, y) = (Double(corner.x), Double(corner.y))
            let (u, v) = (Double(point.x), Double(point.y))
            rows.append([x, y, 1, 0, 0, 0, -u * x, -u * y, u])
            rows.append([0, 0, 0, x, y, 1, -v * x, -v * y, v])
        }
        for column in 0..<8 {
            let pivot = (column..<8).max { abs(rows[$0][column]) < abs(rows[$1][column]) }!
            rows.swapAt(column, pivot)
            for row in 0..<8 where row != column {
                let factor = rows[row][column] / rows[column][column]
                for i in column...8 { rows[row][i] -= factor * rows[column][i] }
            }
        }
        return (0..<8).map { Float(rows[$0][8] / rows[$0][$0]) } + [1]
    }
}
