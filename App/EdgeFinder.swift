import Foundation

/// Finds the edges of a page in a camera picture, close to where they are expected.
///
/// Along every side it looks at 40 places and searches for a step from bright
/// (paper) to darker (desk). Then it picks the straight line that most of the
/// steps agree on. A hand can hide a large part of a side, because the
/// places that are still visible are enough to draw the line.
struct EdgeFinder {
    static let placesPerSide = 40

    /// One side of the page as seen in the picture.
    struct Side {
        /// 0 is the top, then clockwise: right, bottom, left.
        var index: Int
        /// The pixels on the paper's edge that agree on one line.
        var points: [Pixel] = []
        /// For all 40 places: does the edge show there? Nil is outside the picture.
        var isVisible: [Bool?] = Array(repeating: nil, count: placesPerSide)

        /// How many of the points have the table behind them. Behind a printed
        /// line comes paper again.
        var lastingPoints = 0
        /// The typical step in brightness from the paper to the table.
        var step: Float = 0
        /// Every clear step to the table that was seen, also beside the line.
        var steps: [(place: Int, pixel: Pixel, drop: Float)] = []

        /// Most of it is a thin line, so it could be printed on the paper.
        var isThinLine: Bool { lastingPoints * 2 < points.count }
        /// Enough to trust this side.
        var isGood: Bool { points.count >= 12 }
        /// Almost all of it can be seen.
        var isClear: Bool { points.count >= 26 }
        /// The same for a side that is partly outside the picture.
        var isClearInView: Bool { isGood && points.count * 3 >= placesInView * 2 }
        var placesInView: Int { isVisible.lazy.filter { $0 != nil }.count }
    }

    /// Also sees the faint edges of white paper on a pale table, and a table
    /// that's brighter than the paper. It's a little less steady that way, so
    /// it's only for pages that need it.
    var isSensitive = false

    /// The smallest brightness step that counts as an edge, from 0 to 255.
    private var smallestStep: Float { isSensitive ? 3 : 6 }
    /// How far behind a step to look for paper again, in pixels.
    private static let farBehind = 9
    /// How far behind a step a blurred line can end, in pixels.
    private static let widestLine = 20
    /// How far a point may be from the line, in pixels.
    private let lineTolerance: Float = 1.8

    /// How far the foot of a pad of paper can stick out in the picture, in metres.
    private static let highestPad: Float = 0.010

    /// How much a thin dark line counts, compared with a step to a darker desk.
    /// It can be a printed line, or the shadow under white paper on a white table.
    private let thinLineWeight: Float = 0.4

    private struct Candidate {
        var place: Int
        /// Distance from the expected edge, in pixels. Positive is off the page.
        var offset: Float
        var weight: Float
        /// It stays darker behind the step, which a printed line doesn't.
        var lasts: Bool
        /// The step in brightness.
        var drop: Float
    }

    /// - Parameters:
    ///   - searchDistance: how far from the expected edge to look, in metres.
    ///   - only: the sides to look at. The others come back empty.
    func findSides(
        of page: Page,
        in image: GrayImage,
        camera: CameraView,
        searchDistance: Float,
        outline: PageOutlineShape? = nil,
        only: Set<Int>? = nil
    ) -> [Side] {
        let corners = page.corners.compactMap(camera.pixel)
        guard corners.count == 4 else { return [] }

        let middle = corners.reduce(Pixel.zero, +) / 4
        let pixelsPerMetre = camera.pixelsPerMetre(at: page.pose.center)
        let wantedReach = searchDistance * pixelsPerMetre
        let reach = min(90, max(10, wantedReach))

        return (0..<4).map { index in
            if let only, !only.contains(index) { return Side(index: index) }
            return findSide(
                index: index,
                from: corners[index],
                to: corners[(index + 1) % 4],
                pageMiddle: middle,
                reach: reach,
                padHeight: Self.highestPad * pixelsPerMetre,
                bends: outline?.offsets[index].map { $0 * pixelsPerMetre },
                image: image
            )
        }
    }

    private func findSide(
        index: Int,
        from start: Pixel,
        to end: Pixel,
        pageMiddle: Pixel,
        reach: Float,
        padHeight: Float,
        bends: [Float]?,
        image: GrayImage
    ) -> Side {
        var side = Side(index: index)
        let along = end - start
        let sideLength = (along * along).sum().squareRoot()
        guard sideLength > 40 else { return side }

        let direction = along / sideLength
        var outward = Pixel(direction.y, -direction.x)
        if ((pageMiddle - start) * outward).sum() > 0 {
            outward = -outward
        }

        // Stay away from the corners, where two edges meet.
        func position(of place: Int) -> Pixel {
            start + along * (0.04 + 0.92 * Float(place) / Float(Self.placesPerSide - 1))
        }

        var candidates: [Candidate] = []
        for place in 0..<Self.placesPerSide {
            // A curled sheet isn't straight, so look where its edge was before.
            let bend = outward * (bends?[place] ?? 0)
            let steps = findSteps(
                at: position(of: place) + bend,
                direction: direction,
                outward: outward,
                reach: reach,
                image: image
            )
            guard let steps else { continue }

            side.isVisible[place] = false
            for step in steps where step.lasts { side.steps.append((place, position(of: place) + bend + outward * step.offset, step.drop)) }
            candidates += steps.map { Candidate(place: place, offset: $0.offset, weight: $0.weight, lasts: $0.lasts, drop: $0.drop) }
        }

        let line = pointsOnBestLine(candidates, reach: reach, padHeight: padHeight)
        side.lastingPoints = line.lazy.filter(\.lasts).count
        if !line.isEmpty { side.step = line.map(\.drop).sorted()[line.count / 2] }
        for candidate in line {
            side.isVisible[candidate.place] = true
            side.points.append(position(of: candidate.place) + outward * candidate.offset)
        }
        return side
    }

    /// Looks across the expected edge and returns the three clearest steps from
    /// bright to dark. Returns nil if this place is outside the picture.
    private func findSteps(
        at position: Pixel,
        direction: Pixel,
        outward: Pixel,
        reach: Float,
        image: GrayImage
    ) -> [(offset: Float, weight: Float, lasts: Bool, drop: Float)]? {
        // The strip is a bit longer than the search, to see what comes behind a
        // step at its end.
        let margin = Self.farBehind
        let count = (Int(reach) + margin) * 2 + 1
        var brightness: [Float] = []
        brightness.reserveCapacity(count)

        for step in 0..<count {
            let across = position + outward * Float(step - Int(reach) - margin)
            // Average a few pixels along the edge, which removes camera noise.
            var sum: Float = 0
            for shift in -2...2 {
                guard let value = image.brightness(at: across + direction * Float(shift * 2)) else {
                    return nil
                }
                sum += value
            }
            brightness.append(sum / 5)
        }

        // The drop at a position: the three pixels before it minus the three after it.
        var drops = [Float](repeating: 0, count: count)
        for i in 3..<(count - 3) {
            let inside = brightness[i - 3] + brightness[i - 2] + brightness[i - 1]
            let outside = brightness[i + 1] + brightness[i + 2] + brightness[i + 3]
            drops[i] = (inside - outside) / 3
        }

        var steps: [(offset: Float, weight: Float, lasts: Bool, drop: Float)] = []
        for i in (margin + 3)..<(count - margin - 3) {
            let isDrop = drops[i] >= smallestStep && drops[i] >= drops[i - 1] && drops[i] > drops[i + 1]
            let isRise = isSensitive && drops[i] <= -smallestStep
                && drops[i] <= drops[i - 1] && drops[i] < drops[i + 1]
                && isBrighterDesk(brightness, after: i)
            guard isDrop || isRise else { continue }

            let lasts = isRise || staysDark(brightness, after: i, drop: drops[i])
            let weight = isRise ? 1 : 1 + min(1, drops[i] / 40)

            // Fit a small curve through the peak to get between whole pixels.
            let curve = drops[i - 1] - 2 * drops[i] + drops[i + 1]
            let shift = abs(curve) > 0.001 ? (drops[i - 1] - drops[i + 1]) / (2 * curve) : 0
            steps.append((
                offset: Float(i - Int(reach) - margin) + min(0.5, max(-0.5, shift)),
                weight: weight * (lasts ? 1 : thinLineWeight),
                lasts: lasts,
                drop: abs(drops[i])
            ))
        }
        return Array(steps.sorted { $0.weight > $1.weight }.prefix(3))
    }

    /// Behind the paper's edge comes the desk, which stays darker. Behind a
    /// printed or drawn line comes paper again, so that's probably no edge.
    private func staysDark(_ brightness: [Float], after step: Int, drop: Float) -> Bool {
        let near = 5
        let far = Self.farBehind
        let inside = brightness[(step - far)...(step - near)].reduce(0, +)
        let outside = brightness[(step + near)...(step + far)].reduce(0, +)
        let lastingDrop = (inside - outside) / Float(far - near + 1)
        guard lastingDrop > max(2.5, 0.2 * drop) else { return false }

        // Print can be wider than that, above all in a blurred picture. Then the
        // paper's margin comes after it. On a table with bright spots, only the
        // next few millimetres can tell.
        let paper = inside / Float(far - near + 1)
        let end = isSensitive ? brightness.count : min(brightness.count, step + Self.widestLine)
        let asBright = brightness[(step + 3)..<end].filter { $0 > paper - 0.3 * drop }
        return asBright.count < 4
    }

    /// The desk can be brighter than paper in the shade. Both sides of the step
    /// have to be plain, because print and the margin behind it look similar.
    private func isBrighterDesk(_ brightness: [Float], after step: Int) -> Bool {
        let inside = brightness[(step - Self.farBehind)...(step - 3)]
        let outside = brightness[(step + 3)...(step + Self.farBehind)]
        guard let darkest = inside.min(), let brightest = inside.max(),
              let darkestOutside = outside.min(), let brightestOutside = outside.max()
        else { return false }
        return brightest - darkest < 7 && brightestOutside - darkestOutside < 12 && darkestOutside > brightest
    }

    /// A straight line through some of the steps.
    private struct Line {
        var points: [Candidate] = []
        var score: Float = 0
        var offsetAtMiddle: Float = 0
    }

    private func pointsOnBestLine(_ candidates: [Candidate], reach: Float, padHeight: Float) -> [Candidate] {
        var line = bestLine(candidates, reach: reach)

        // A pad of paper shows two lines: the edge of the top sheet and, a bit
        // further out, the foot of the pad. The top sheet is the one that counts.
        // A frame printed near the edge isn't a sheet: behind it comes paper again.
        let further = candidates.filter { candidate in
            candidate.lasts && !line.points.contains { $0.place == candidate.place && $0.offset <= candidate.offset + 2.5 }
        }
        let inner = bestLine(further, reach: reach)
        let distance = line.offsetAtMiddle - inner.offsetAtMiddle
        if inner.score > line.score * 0.6, inner.points.count >= 20, distance > 2.5, distance < padHeight {
            line = inner
        }

        // The other way round: a thin line with a real edge further out was
        // printed on the paper.
        if line.points.filter(\.lasts).count * 2 < line.points.count {
            let beyond = candidates.filter { $0.lasts && $0.offset > line.offsetAtMiddle + 2.5 }
            let edge = bestLine(beyond, reach: reach)
            if edge.points.count >= 14 {
                line = edge
            }
        }

        // Keep one step for each place.
        var usedPlaces = Set<Int>()
        return line.points.filter { usedPlaces.insert($0.place).inserted }
    }

    /// Tries lines through pairs of steps and keeps the one with most support.
    private func bestLine(_ candidates: [Candidate], reach: Float) -> Line {
        var best = Line()
        let middlePlace = Float(Self.placesPerSide - 1) / 2

        for (i, first) in candidates.enumerated() {
            for second in candidates[(i + 1)...] where second.place - first.place >= 8 {
                let slope = (second.offset - first.offset) / Float(second.place - first.place)
                let offsetAtMiddle = first.offset + slope * (middlePlace - Float(first.place))
                guard abs(slope) * middlePlace < reach else { continue }

                func isOnLine(_ candidate: Candidate) -> Bool {
                    let expected = first.offset + slope * Float(candidate.place - first.place)
                    return abs(candidate.offset - expected) < lineTolerance
                }
                var score: Float = 0
                for candidate in candidates where isOnLine(candidate) {
                    score += candidate.weight
                }
                // When two lines are about as good, the expected place wins.
                score *= 1 - 0.25 * min(1, abs(offsetAtMiddle) / reach)

                if score > best.score {
                    best = Line(
                        points: candidates.filter(isOnLine), score: score, offsetAtMiddle: offsetAtMiddle
                    )
                }
            }
        }
        return best
    }
}
