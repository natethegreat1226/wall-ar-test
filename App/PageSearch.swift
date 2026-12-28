import Foundation

/// Looks for a sheet of a known size anywhere on the table.
///
/// PageTracker only looks close to where the page was. When the paper has been
/// moved further, this finds it again. It looks at the table from straight
/// above, tries every place and direction, and keeps the ones where all four
/// sides show a step from bright (paper) to darker (table).
struct PageSearch {
    /// The table is searched this far from the page's last place, in metres.
    private let reach: Float = 0.45
    /// The size of one square of the view from above, in metres.
    private let square: Float = 0.008
    /// Degrees between two tried directions.
    private let turnStep = 5
    /// A larger step in brightness counts no more than this one, so that a
    /// black object doesn't outshine faint paper.
    private let largestStep: Float = 14

    /// A place on the view from above, in squares from its middle.
    private struct Place {
        var x: Int
        var y: Int
        var turn: Float
        var score: Float
    }

    /// Returns rough places for the sheet, the most likely first.
    func findPlaces(for page: Page, in image: GrayImage, camera: CameraView, most: Int = 5) -> [Page] {
        let size = Int(2 * reach / square) | 1
        let above = lookFromAbove(at: page.pose, image: image, camera: camera, size: size)
        let columns = Int((page.width / square).rounded())
        let rows = Int((page.height / square).rounded())
        guard columns > 4, rows > 4, columns < size - 4, rows < size - 4 else { return [] }

        // The best place for every direction. Half a turn looks the same.
        var places: [Place] = []
        for degrees in stride(from: -90, to: 90, by: turnStep) {
            let turn = Float(degrees) * .pi / 180
            let turned = turnedView(above, size: size, by: turn)
            if let place = bestPlace(in: turned, size: size, columns: columns, rows: rows, turn: turn) {
                places.append(place)
            }
        }

        var found: [Page] = []
        for place in places.sorted(by: { $0.score > $1.score }) {
            let right = Float(place.x) * square
            let up = Float(place.y) * square
            let (cosine, sine) = (Float(cos(Double(place.turn))), Float(sin(Double(place.turn))))
            let pose = page.pose
            var result = page
            result.pose.right = pose.right * cosine + pose.up * sine
            result.pose.up = pose.up * cosine - pose.right * sine
            result.pose.center = pose.center + result.pose.right * right + result.pose.up * up
            if !found.contains(where: { $0.largestCornerDistance(to: result) < 0.03 }) {
                found.append(result)
            }
            if found.count == most { break }
        }
        return found
    }

    /// The brightness of the table around a place, as if seen from straight
    /// above. Squares outside the camera's picture are not a number.
    private func lookFromAbove(
        at pose: PicturePose, image: GrayImage, camera: CameraView, size: Int
    ) -> [Float] {
        var result = [Float](repeating: .nan, count: size * size)
        let parts: [Float] = [-0.25, 0.25]
        for row in 0..<size {
            for column in 0..<size {
                var sum: Float = 0
                for partX in parts {
                    for partY in parts {
                        let right = (Float(column - size / 2) + partX) * square
                        let up = (Float(row - size / 2) + partY) * square
                        let point = pose.center + pose.right * right + pose.up * up
                        sum += camera.pixel(of: point).flatMap(image.brightness) ?? .nan
                    }
                }
                result[row * size + column] = sum / 4
            }
        }
        return result
    }

    private func turnedView(_ view: [Float], size: Int, by turn: Float) -> [Float] {
        let (cosine, sine) = (Float(cos(Double(turn))), Float(sin(Double(turn))))
        let middle = Float(size / 2)
        var result = [Float](repeating: .nan, count: size * size)
        for row in 0..<size {
            for column in 0..<size {
                let x = Float(column) - middle
                let y = Float(row) - middle
                let fromX = Int((x * cosine - y * sine + middle).rounded())
                let fromY = Int((x * sine + y * cosine + middle).rounded())
                if fromX >= 0, fromY >= 0, fromX < size, fromY < size {
                    result[row * size + column] = view[fromY * size + fromX]
                }
            }
        }
        return result
    }

    private func bestPlace(in view: [Float], size: Int, columns: Int, rows: Int, turn: Float) -> Place? {
        // Sums of the steps along every column and row, so that the steps along
        // a whole side take only two numbers.
        var toRight = [Float](repeating: 0, count: (size + 1) * size)
        var toTop = [Float](repeating: 0, count: size * (size + 1))
        func step(_ from: Float, _ to: Float) -> Float {
            let step = from - to
            return step.isFinite ? min(largestStep, max(-largestStep, step)) : 0
        }
        for row in 0..<size {
            for column in 0..<size {
                // Compare with the square after the next, because the edge itself
                // can lie anywhere in the one between.
                let here = view[row * size + column]
                let right = column + 2 < size ? step(here, view[row * size + column + 2]) : 0
                let top = row + 2 < size ? step(here, view[(row + 2) * size + column]) : 0
                toRight[(row + 1) * size + column] = toRight[row * size + column] + right
                toTop[row * (size + 1) + column + 1] = toTop[row * (size + 1) + column] + top
            }
        }

        var best: Place?
        for bottom in 1..<(size - rows - 2) {
            for left in 1..<(size - columns - 2) {
                let (top, right) = (bottom + rows, left + columns)
                func alongColumn(_ column: Int) -> Float {
                    (toRight[top * size + column] - toRight[bottom * size + column]) / Float(rows)
                }
                func alongRow(_ row: Int) -> Float {
                    (toTop[row * (size + 1) + right] - toTop[row * (size + 1) + left]) / Float(columns)
                }
                // Going right and up, brightness drops at the far sides and
                // rises at the near ones.
                let sides = SIMD4(
                    alongColumn(right - 1), -alongColumn(left - 1), alongRow(top - 1), -alongRow(bottom - 1)
                )
                // A sheet shows on all sides, so the weakest one counts extra.
                let score = sides.sum() + 2 * sides.min()
                if score > (best?.score ?? 0) {
                    best = Place(
                        x: (left + right) / 2 - size / 2, y: (bottom + top) / 2 - size / 2,
                        turn: turn, score: score
                    )
                }
            }
        }
        return best
    }
}
