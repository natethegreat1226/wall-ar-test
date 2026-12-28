import Foundation

/// A slide over a flat surface in metres, and a turn in radians.
struct Shift {
    var right: Float = 0
    var up: Float = 0
    var turn: Float = 0

    init(right: Float = 0, up: Float = 0, turn: Float = 0) {
        self.right = right
        self.up = up
        self.turn = turn
    }

    init(from old: PicturePose, to new: PicturePose) {
        let move = new.center - old.center
        right = dot(move, old.right)
        up = dot(move, old.up)
        turn = -dot(new.up, old.right)
    }

    /// A turn counts as far as it moves the edge of a sheet, 15 cm out.
    var squaredSize: Float { right * right + up * up + turn * turn * 0.15 * 0.15 }
    var size: Float { squaredSize.squareRoot() }

    func applied(to pose: PicturePose) -> PicturePose {
        var result = pose
        result.center += pose.right * right + pose.up * up
        result.up = normalized(pose.up - pose.right * turn)
        result.right = cross(result.up, pose.normal)
        return result
    }

    static func combine(_ a: Shift, _ b: Shift, _ action: (Float, Float) -> Float) -> Shift {
        Shift(right: action(a.right, b.right), up: action(a.up, b.up), turn: action(a.turn, b.turn))
    }
    static func + (a: Shift, b: Shift) -> Shift { combine(a, b, +) }
    static func - (a: Shift, b: Shift) -> Shift { combine(a, b, -) }
    static func * (a: Shift, factor: Float) -> Shift { combine(a, a) { value, _ in value * factor } }
    static func / (a: Shift, divisor: Float) -> Shift { a * (1 / divisor) }
}

/// Turns many slightly wrong measurements into calm corrections.
///
/// Every look is off by a millimetre or so, each time in another direction.
/// Moving along with that would make the picture tremble. So it only moves
/// when the last looks agree on where it should go.
struct Steadier {
    /// How many looks have to agree. There is a look about every 0.03 s.
    private let looksToCompare = 12
    private let fewestLooks = 4
    /// Corrections below this are left alone, in metres.
    private let tinyShift: Float = 0.0005
    /// The share of a correction that is made in one look.
    private let smoothing: Float = 0.3

    /// The corrections that the last looks asked for.
    private var recent: [Shift] = []

    /// Takes in what the newest look asks for, and returns the step to make now.
    mutating func step(towards shift: Shift) -> Shift? {
        recent.append(shift)
        if recent.count > looksToCompare {
            recent.removeFirst()
        }
        guard recent.count >= fewestLooks else { return nil }

        let count = Float(recent.count)
        let mean = recent.reduce(Shift(), +) / count
        let spread = (recent.map { ($0 - mean).squaredSize }.reduce(0, +) / count).squareRoot()
        let doubt = 2 * spread / count.squareRoot()
        guard mean.size > max(tinyShift, doubt) else { return nil }

        let step = mean * smoothing
        // What was seen before is now that much closer.
        recent = recent.map { $0 - step }
        return step
    }
}
