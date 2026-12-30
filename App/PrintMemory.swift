import Foundation

/// Remembers where the dark lines on the page are: print, handwriting and what
/// was drawn so far. When a fold or a hand hides too much of the paper's edges,
/// the page is found again by laying these lines over what the camera sees.
struct PrintMemory {
    /// A dark spot on the page, in metres from its middle.
    private var spots: [SIMD2<Float>] = []
    /// How dark the spots were when they were remembered.
    private var strength: Float = 0

    var isEmpty: Bool { spots.isEmpty }

    private enum Limits {
        /// The size of the squares that are compared, in metres.
        static let cell: Float = 0.001
        /// How far around the page to look, in squares.
        static let margin = 44
        /// The farthest move that is looked for, in squares, and the most turn.
        static let reach = 40
        static let turns: Float = 6 * .pi / 180
        /// The same number of spots from every part of the page, so that one dark
        /// drawing doesn't decide alone.
        static let part = 18
        static let spotsPerPart = 12
        static let fewestSpots = 250
        static let fewestParts = 24
        /// Paler lines, such as squared paper, look the same everywhere.
        static let darkness: Float = 0.12
        static let match: Float = 0.5
        static let paleMatch: Float = 0.35
        static let farBetter: Float = 2.2
        static let clearlyBetter: Float = 1.7
        static let betterThanElsewhere: Float = 1.3
        static let betterThanHere: Float = 1.35
    }

    /// Dark lines around the page, seen from above. Shadows and shading are left out.
    private struct Map {
        var width: Int, height: Int
        var values: [Float]

        init(of page: Page, image: GrayImage, camera: CameraView, margin: Int) {
            width = Int(page.width / Limits.cell) + 2 * margin
            height = Int(page.height / Limits.cell) + 2 * margin
            var light = [Float](repeating: -1, count: width * height)
            for row in 0..<height {
                for column in 0..<width {
                    let spot = SIMD2(
                        (Float(column) + 0.5 - Float(width) / 2) * Limits.cell,
                        (Float(height) / 2 - Float(row) - 0.5) * Limits.cell
                    )
                    if let pixel = camera.pixel(of: page.point(spot)), let value = image.brightness(at: pixel) {
                        light[row * width + column] = value
                    }
                }
            }
            // Compare each square with the 15 mm around it.
            let radius = 7
            var sums = [Float](repeating: 0, count: (width + 1) * (height + 1))
            var counts = sums
            for row in 0..<height {
                var sum: Float = 0, count: Float = 0
                for column in 0..<width {
                    let value = light[row * width + column]
                    if value >= 0 { sum += value; count += 1 }
                    let i = (row + 1) * (width + 1) + column + 1
                    sums[i] = sums[i - width - 1] + sum
                    counts[i] = counts[i - width - 1] + count
                }
            }
            values = [Float](repeating: 0, count: width * height)
            for row in 0..<height {
                let top = max(0, row - radius) * (width + 1), bottom = min(height, row + radius + 1) * (width + 1)
                for column in 0..<width where light[row * width + column] >= 0 {
                    let left = max(0, column - radius), right = min(width, column + radius + 1)
                    let count = counts[bottom + right] - counts[top + right] - counts[bottom + left] + counts[top + left]
                    let mean = (sums[bottom + right] - sums[top + right] - sums[bottom + left] + sums[top + left]) / max(1, count)
                    let dark = 1 - light[row * width + column] / max(1, mean)
                    // The hand and the pen are much darker than a line, but count the same.
                    values[row * width + column] = min(0.35, max(0, dark - 0.05))
                }
            }
        }

        /// The darkest of each square and its neighbours, so that a line is still
        /// found when it's a millimetre off.
        func widened() -> Map {
            var result = self
            for row in 1..<(height - 1) {
                for column in 1..<(width - 1) {
                    let i = row * width + column
                    result.values[i] = max(values[i], values[i - 1], values[i + 1], values[i - width], values[i + width])
                }
            }
            return result
        }

        /// Each square mixed with its neighbours.
        func softened() -> Map {
            var result = self
            for row in 1..<(height - 1) {
                for column in 1..<(width - 1) {
                    let i = row * width + column
                    let sides = values[i - 1] + values[i + 1] + values[i - width] + values[i + width]
                    let corners = values[i - width - 1] + values[i - width + 1] + values[i + width - 1] + values[i + width + 1]
                    result.values[i] = values[i] / 4 + sides / 8 + corners / 16
                }
            }
            return result
        }
    }

    /// Remembers the lines while the page is surely in place. Where a hand is,
    /// nothing is learned.
    mutating func learn(_ page: Page, image: GrayImage, camera: CameraView, hand: [Bool]?) {
        let map = Map(of: page, image: image, camera: camera, margin: 0)
        var found: [SIMD2<Float>] = []
        var total: Float = 0, parts = 0
        let part = Limits.part
        // The outermost centimetre is left out: the paper's edge isn't print.
        for top in stride(from: 10, to: map.height - 10 - part / 2, by: part) {
            for left in stride(from: 10, to: map.width - 10 - part / 2, by: part) {
                var dark: [(value: Float, index: Int)] = []
                for row in top..<min(top + part, map.height - 10) {
                    for column in left..<min(left + part, map.width - 10) {
                        let value = map.values[row * map.width + column]
                        guard value > Limits.darkness else { continue }
                        if let hand {
                            let square = row * HandMask.rows / map.height * HandMask.columns + column * HandMask.columns / map.width
                            if hand[square] { continue }
                        }
                        dark.append((value, row * map.width + column))
                    }
                }
                guard dark.count >= 4 else { continue }
                // A part that is mostly dark is something lying on the page.
                guard dark.count < part * part / 3 else { continue }
                parts += 1
                for (value, index) in dark.sorted(by: { $0.value > $1.value }).prefix(Limits.spotsPerPart) {
                    total += value
                    found.append(SIMD2(
                        (Float(index % map.width) + 0.5 - Float(map.width) / 2) * Limits.cell,
                        (Float(map.height) / 2 - Float(index / map.width) - 0.5) * Limits.cell
                    ))
                }
            }
        }
        // Under a hand there's less to see, so what was known before is better.
        guard found.count >= Limits.fewestSpots, parts >= Limits.fewestParts, found.count * 5 >= spots.count * 4 else { return }
        spots = found
        strength = total / Float(found.count)
    }

    /// Whether the lines in this part of the page are gone, while the others still
    /// show. The part is a shape without dents, in metres from the page's middle.
    func isGone(in shape: [SIMD2<Float>], page: Page, image: GrayImage, camera: CameraView) -> Bool {
        var inside = (seen: 0, all: 0), outside = (seen: 0, all: 0)
        func shows(_ spot: SIMD2<Float>) -> Bool {
            func light(_ right: Float, _ up: Float) -> Float? {
                camera.pixel(of: page.point(spot + SIMD2(right, up))).flatMap(image.brightness)
            }
            let around = [light(0.005, 0), light(-0.005, 0), light(0, 0.005), light(0, -0.005)].compactMap { $0 }.sorted()
            let here = [light(0, 0), light(0.0008, 0), light(-0.0008, 0), light(0, 0.0008), light(0, -0.0008)].compactMap { $0 }.min()
            guard around.count == 4, let here else { return false }
            return here < around[2] * 0.88
        }
        for spot in spots {
            let sides = shape.indices.map { i -> Float in
                let along = shape[(i + 1) % shape.count] - shape[i], to = spot - shape[i]
                return along.x * to.y - along.y * to.x
            }
            if sides.allSatisfy({ $0 > 0 }) || sides.allSatisfy({ $0 < 0 }) {
                inside.all += 1
                if shows(spot) { inside.seen += 1 }
            } else {
                outside.all += 1
                if shows(spot) { outside.seen += 1 }
            }
        }
        guard inside.all >= 25, outside.all >= 100 else { return false }
        let left = Float(inside.seen) / Float(inside.all), rest = Float(outside.seen) / Float(outside.all)
        return rest > 0.5 && left < rest * 0.6
    }

    /// Where the page is by now, if its lines clearly say so.
    func find(near page: Page, image: GrayImage, camera: CameraView) -> Shift? {
        guard !spots.isEmpty else { return nil }
        let map = Map(of: page, image: image, camera: camera, margin: Limits.margin)
        let wide = map.widened()

        func score(_ map: Map, _ right: Float, _ up: Float, _ turn: Float, every: Int) -> Float {
            var sum: Float = 0
            var i = 0, count: Float = 0
            let (middleX, middleY) = (Float(map.width) / 2, Float(map.height) / 2)
            while i < spots.count {
                let spot = spots[i] / Limits.cell
                let column = Int(middleX + spot.x - spot.y * turn + right)
                let row = Int(middleY - spot.y - spot.x * turn - up)
                if column >= 0, row >= 0, column < map.width, row < map.height { sum += map.values[row * map.width + column] }
                count += 1
                i += every
            }
            return sum / (count * strength)
        }

        // Between the squares, for the last half millimetre and the last bit of turn.
        // On softened lines, or places that fall right on the squares would win.
        let soft = map.softened()
        func exactScore(_ right: Float, _ up: Float, _ turn: Float) -> Float {
            var sum: Float = 0
            let (middleX, middleY) = (Float(map.width) / 2 - 0.5, Float(map.height) / 2 - 0.5)
            for spot in spots {
                let (x, y) = (spot.x / Limits.cell, spot.y / Limits.cell)
                let column = middleX + x - y * turn + right, row = middleY - y - x * turn - up
                guard column >= 0, row >= 0, column < Float(map.width - 1), row < Float(map.height - 1) else { continue }
                let i = Int(row) * map.width + Int(column)
                let (partX, partY) = (column - Float(Int(column)), row - Float(Int(row)))
                sum += (soft.values[i] * (1 - partX) + soft.values[i + 1] * partX) * (1 - partY)
                    + (soft.values[i + map.width] * (1 - partX) + soft.values[i + map.width + 1] * partX) * partY
            }
            return sum
        }

        // Roughly first, in steps of 2 mm and 1.5 degrees. A few spots are enough to
        // rule out most places.
        typealias Try = (right: Float, up: Float, turn: Float, score: Float)
        var rough: [Try] = []
        let step = Limits.turns / 4
        for turn in -4...4 {
            for right in stride(from: -Limits.reach, through: Limits.reach, by: 2) {
                for up in stride(from: -Limits.reach, through: Limits.reach, by: 2) {
                    let (x, y, angle) = (Float(right), Float(up), Float(turn) * step)
                    rough.append((x, y, angle, score(wide, x, y, angle, every: 11)))
                }
            }
        }
        rough.sort { $0.score > $1.score }
        func closer(_ tries: some Sequence<Try>) -> Try? {
            tries.map { ($0.right, $0.up, $0.turn, score(wide, $0.right, $0.up, $0.turn, every: 3)) }.max { $0.3 < $1.3 }
        }
        guard var best = closer(rough.prefix(80)) else { return nil }
        let others = rough.lazy.filter { abs($0.right - best.right) > 6 || abs($0.up - best.up) > 6 }.prefix(80)
        let elsewhere = closer(others)?.score ?? 0
        guard best.score > elsewhere * Limits.betterThanElsewhere else { return nil }
        // In dim light the lines are paler than they were, but no other place comes close.
        // A ring looks the same however it's turned, so other turns count as well.
        let turned = closer(rough.lazy.filter { abs($0.turn - best.turn) > 2.5 * step }.prefix(80))?.score ?? 0
        let isOnlyPlace = best.score > max(elsewhere, turned) * Limits.clearlyBetter && abs(best.turn) < Limits.turns - step / 2

        // Then closely around it, and once more around the best of those.
        best.score = 0
        for _ in 0..<2 {
            let start = best
            for turn in -4...4 {
                for right in -4...4 {
                    for up in -4...4 {
                        let (x, y) = (start.right + Float(right) * 0.5, start.up + Float(up) * 0.5)
                        let angle = start.turn + Float(turn) * step / 5
                        let value = exactScore(x, y, angle)
                        if value > best.score { best = (x, y, angle, value) }
                    }
                }
            }
        }
        best.score = score(map, best.right, best.up, best.turn, every: 1)
        let here = score(map, 0, 0, 0, every: 1)
        guard best.score > Limits.match || isOnlyPlace && best.score > max(Limits.paleMatch, here * Limits.farBetter),
              best.score > here * Limits.betterThanHere else { return nil }
        return Shift(right: best.right * Limits.cell, up: best.up * Limits.cell, turn: best.turn)
    }
}
