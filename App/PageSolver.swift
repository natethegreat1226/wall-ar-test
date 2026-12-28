import Foundation

/// Moves, turns and resizes a page until its sides lie on the edges that were
/// seen in one or more camera pictures (least squares, Gauss-Newton).
struct PageSolver {
    /// The edges seen in one picture, and where the camera was.
    struct View {
        var camera: CameraView
        var sides: [EdgeFinder.Side]
    }

    /// What the solver may change.
    enum Freedom {
        /// Slide and turn on the desk.
        case place
        /// Also the height of the desk, for a known size seen from one side.
        case placeAndHeight
        /// Also the width and height. Used for the first fit.
        case placeAndSize
        /// Also the height of the desk and its tilt. Needs several views.
        case everything
        /// Everything except the size, for a sheet with a known size.
        case placeAndDesk

        /// Positions in `expectedChange`.
        fileprivate var values: [Int] {
            switch self {
            case .place: return [0, 1, 2]
            case .placeAndHeight: return [0, 1, 2, 5]
            case .placeAndSize: return [0, 1, 2, 3, 4]
            case .everything: return [0, 1, 2, 3, 4, 5, 6, 7]
            case .placeAndDesk: return [0, 1, 2, 5, 6, 7]
            }
        }
    }

    struct Solution {
        var page: Page
        /// The typical distance between the page's sides and the edges, in pixels.
        var mismatch: Float
    }

    /// Two passes per picture point are enough, since the start is always close.
    private let passes = 6
    /// Points further off than this (in pixels) lose influence.
    private let outlierDistance: Float = 2.5

    /// How far each value may reasonably change, in the order of `moved(_:by:)`.
    /// This keeps the page still in directions that no visible edge can measure.
    private let expectedChange: [Double] = [
        0.005, 0.005, 0.02, // sideways, upwards (m), turn (rad)
        0.05, 0.05, // width, height (m)
        0.02, 0.05, 0.05, // desk height (m), tilts (rad)
    ]

    func solve(_ start: Page, views: [View], freedom: Freedom) -> Solution? {
        let values = freedom.values
        let size = values.count
        func page(changedBy change: [Double]) -> Page {
            var all = [Double](repeating: 0, count: expectedChange.count)
            for (value, amount) in zip(values, change) {
                all[value] = amount
            }
            return moved(start, by: all)
        }
        var change = [Double](repeating: 0, count: size)

        for _ in 0..<passes {
            var matrix = [[Double]](repeating: [Double](repeating: 0, count: size), count: size)
            var vector = [Double](repeating: 0, count: size)
            for i in 0..<size {
                let stiffness = 1 / (expectedChange[values[i]] * expectedChange[values[i]])
                matrix[i][i] = stiffness
                vector[i] = -stiffness * change[i]
            }

            let now = distances(page(changedBy: change), views: views)
            guard now.count >= 12 else { return nil }

            // See how every distance reacts to a tiny change of each value.
            let nudge = 0.0001
            let reactions: [[Float]] = (0..<size).map { i in
                var nudged = change
                nudged[i] += nudge
                return distances(page(changedBy: nudged), views: views)
            }
            guard reactions.allSatisfy({ $0.count == now.count }) else { return nil }

            for point in now.indices {
                let distance = Double(now[point])
                let limit = Double(outlierDistance)
                let weight = abs(distance) <= limit ? 1 : limit / abs(distance)
                let slopes = reactions.map { (Double($0[point]) - distance) / nudge }
                for i in 0..<size {
                    vector[i] -= weight * slopes[i] * distance
                    for j in 0..<size {
                        matrix[i][j] += weight * slopes[i] * slopes[j]
                    }
                }
            }

            guard let step = Self.solveEquations(matrix, vector) else { return nil }
            for i in 0..<size {
                change[i] += step[i]
            }
        }

        let result = page(changedBy: change)
        guard result.width > 0.03, result.height > 0.03 else { return nil }

        let remaining = distances(result, views: views).map(abs).sorted()
        guard !remaining.isEmpty else { return nil }
        return Solution(page: result, mismatch: remaining[remaining.count / 2])
    }

    /// The distance in pixels from every seen edge point to the page's side.
    private func distances(_ page: Page, views: [View]) -> [Float] {
        let corners = page.corners
        var result: [Float] = []

        for view in views {
            for side in view.sides where side.isGood {
                guard
                    let start = view.camera.pixel(of: corners[side.index]),
                    let end = view.camera.pixel(of: corners[(side.index + 1) % 4])
                else { continue }

                let along = end - start
                let sideLength = max(1, (along * along).sum().squareRoot())
                let across = Pixel(along.y, -along.x) / sideLength
                result += side.points.map { (($0 - start) * across).sum() }
            }
        }
        return result
    }

    private func moved(_ page: Page, by change: [Double]) -> Page {
        func value(_ i: Int) -> Float {
            Float(change[i])
        }

        var result = page
        let pose = page.pose
        result.pose.center += pose.right * value(0) + pose.up * value(1) + pose.normal * value(5)
        result.width += value(3)
        result.height += value(4)

        // Turn on the desk, then tilt around the page's two directions.
        let turn = pose.normal * value(2) + pose.right * value(6) + pose.up * value(7)
        let up = rotated(pose.up, by: turn)
        let normal = rotated(pose.normal, by: turn)
        result.pose.up = up
        result.pose.normal = normal
        result.pose.right = cross(up, normal)
        return result
    }

    /// Turns a direction around an axis. The axis' length is the angle in radians.
    private func rotated(_ direction: Vector, by turn: Vector) -> Vector {
        let angle = length(turn)
        guard angle > 1e-9 else { return direction }

        let axis = turn / angle
        let cosine = Float(cos(Double(angle)))
        let sine = Float(sin(Double(angle)))
        return direction * cosine
            + cross(axis, direction) * sine
            + axis * dot(axis, direction) * (1 - cosine)
    }

    /// Solves a small set of linear equations by elimination.
    static func solveEquations(_ matrix: [[Double]], _ vector: [Double]) -> [Double]? {
        var rows = zip(matrix, vector).map { $0 + [$1] }
        let size = rows.count

        for column in 0..<size {
            let pivot = (column..<size).max { abs(rows[$0][column]) < abs(rows[$1][column]) }!
            guard abs(rows[pivot][column]) > 1e-12 else { return nil }
            rows.swapAt(column, pivot)

            for row in 0..<size where row != column {
                let factor = rows[row][column] / rows[column][column]
                for i in column...size {
                    rows[row][i] -= factor * rows[column][i]
                }
            }
        }
        return (0..<size).map { rows[$0][size] / rows[$0][$0] }
    }
}
