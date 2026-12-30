import Foundation

/// Where the picture sits on the wall or the paper, and how large it is.
struct PictureLayout: Codable, Equatable {
    /// In metres on a wall. On paper it follows from `fill`.
    var width: Float = 0.6
    /// On paper: the share of the page that the picture fills. 1 is all of it.
    var fill: Float = 1
    /// How far the picture was moved from the middle, in metres.
    var right: Float = 0
    var up: Float = 0
    /// Counter-clockwise, in radians.
    var rotation: Float = 0

    static let widths: ClosedRange<Float> = 0.05...5
    static let fills: ClosedRange<Float> = 0.1...2

    var isTurnedOnItsSide: Bool {
        abs(sin(Double(rotation))) > 0.7071
    }

    /// The picture's own width and height in metres, before it's rotated.
    /// - Parameter shape: height divided by width.
    func size(shape: Float, page: Page?) -> (width: Float, height: Float) {
        guard let page else { return (width, width * shape) }

        // The largest picture that fits the page the way it's turned now.
        let across = isTurnedOnItsSide ? page.height : page.width
        let along = isTurnedOnItsSide ? page.width : page.height
        let fitting = min(across, along / shape) * fill
        return (fitting, fitting * shape)
    }

    mutating func zoom(by factor: Float) {
        width = min(Self.widths.upperBound, max(Self.widths.lowerBound, width * factor))
        fill = min(Self.fills.upperBound, max(Self.fills.lowerBound, fill * factor))
    }

    mutating func rotate(by angle: Float) {
        rotation += angle
        if rotation > .pi { rotation -= 2 * .pi }
        if rotation < -.pi { rotation += 2 * .pi }
    }

    /// Turns to the next upright position: 0, 90, 180 or 270 degrees.
    mutating func quarterTurn() {
        let quarters = (rotation / (.pi / 2)).rounded() + 1
        rotation = 0
        rotate(by: quarters.truncatingRemainder(dividingBy: 4) * .pi / 2)
    }

    /// Keeps the picture's middle on the page, so it can't get lost.
    mutating func keepOnPage(width: Float, height: Float) {
        right = min(width / 2, max(-width / 2, right))
        up = min(height / 2, max(-height / 2, up))
    }

    /// The part of the picture that lies on the page, as the corners of a shape.
    /// They're measured from the picture's middle, along its own directions, and
    /// go around counter-clockwise. What sticks out over the page is cut off.
    func partOnPage(width: Float, height: Float, pictureSize: (width: Float, height: Float)) -> [SIMD2<Float>] {
        let cosine = Float(cos(Double(rotation)))
        let sine = Float(sin(Double(rotation)))
        let half = SIMD2(pictureSize.width, pictureSize.height) / 2
        var shape = [SIMD2(-half.x, -half.y), SIMD2(half.x, -half.y), half, SIMD2(-half.x, half.y)]
            .map { SIMD2($0.x * cosine - $0.y * sine + right, $0.x * sine + $0.y * cosine + up) }

        // Cut along the page's sides, one after the other.
        for (outward, limit) in [
            (SIMD2<Float>(1, 0), width / 2), (SIMD2(-1, 0), width / 2),
            (SIMD2(0, 1), height / 2), (SIMD2(0, -1), height / 2),
        ] {
            shape = Self.cut(shape, along: outward, at: limit)
        }
        return shape.map {
            let place = $0 - SIMD2(right, up)
            return SIMD2(place.x * cosine + place.y * sine, place.y * cosine - place.x * sine)
        }
    }

    /// Keeps the part of a shape on one side of a line: everything that isn't
    /// further out than the limit.
    private static func cut(_ shape: [SIMD2<Float>], along outward: SIMD2<Float>, at limit: Float) -> [SIMD2<Float>] {
        var kept: [SIMD2<Float>] = []
        for (i, end) in shape.enumerated() {
            let start = shape[(i + shape.count - 1) % shape.count]
            let (before, after) = ((start * outward).sum() - limit, (end * outward).sum() - limit)
            if (before > 0) != (after > 0) { kept.append(start + (end - start) * (before / (before - after))) }
            if after <= 0 { kept.append(end) }
        }
        return kept
    }

    /// The part of the picture that lies on the paper, also where the paper is
    /// folded or lifted. Folded corners are cut out. For the rest, the picture is
    /// cut into small pieces, and each of their corners moves with the paper.
    func shapeOnPage(width: Float, height: Float, pictureSize: (width: Float, height: Float), bend: PageBend) -> PictureShape {
        let part = partOnPage(width: width, height: height, pictureSize: pictureSize)
        guard !bend.isFlat, part.count >= 3 else { return PictureShape(part) }
        let cosine = Float(cos(Double(rotation)))
        let sine = Float(sin(Double(rotation)))
        // On the page, from its middle.
        let whole = part.map { SIMD2($0.x * cosine - $0.y * sine + right, $0.x * sine + $0.y * cosine + up) }
        let holes = bend.folds.map { PageBend.shape(of: $0, width: width, height: height) }

        var result = PictureShape()
        let (columns, rows) = (12, 16)
        for column in 0..<columns {
            let left = (Float(column) / Float(columns) - 0.5) * width
            let strip = Self.cut(
                Self.cut(whole, along: SIMD2(-1, 0), at: -left), along: SIMD2(1, 0), at: left + width / Float(columns)
            )
            for row in 0..<rows where strip.count >= 3 {
                let bottom = (Float(row) / Float(rows) - 0.5) * height
                let piece = Self.cut(
                    Self.cut(strip, along: SIMD2(0, -1), at: -bottom), along: SIMD2(0, 1), at: bottom + height / Float(rows)
                )
                var pieces = [piece]
                for hole in holes { pieces = pieces.flatMap { Self.remove(hole, from: $0) } }
                for piece in pieces where piece.count >= 3 {
                    func onPicture(_ spot: SIMD2<Float>) -> SIMD2<Float> {
                        let place = spot - SIMD2(right, up)
                        return SIMD2(place.x * cosine + place.y * sine, place.y * cosine - place.x * sine)
                    }
                    result.add(
                        piece.map { onPicture($0 + bend.shift(at: $0, width: width, height: height)) },
                        showing: piece.map(onPicture)
                    )
                }
            }
        }
        return result
    }

    /// What's left of a shape without a hole. Neither may have dents.
    private static func remove(_ hole: [SIMD2<Float>], from shape: [SIMD2<Float>]) -> [[SIMD2<Float>]] {
        func area(_ shape: [SIMD2<Float>]) -> Float {
            shape.indices.reduce(Float(0)) { sum, i in
                let (a, b) = (shape[i] - shape[0], shape[(i + 1) % shape.count] - shape[0])
                return sum + (a.x * b.y - a.y * b.x) / 2
            }
        }
        let holeArea = area(hole)
        guard abs(holeArea) > 1e-7 else { return [shape] }
        var pieces: [[SIMD2<Float>]] = []
        var rest = shape
        for i in hole.indices {
            let along = hole[(i + 1) % hole.count] - hole[i]
            let outward = holeArea > 0 ? SIMD2(along.y, -along.x) : SIMD2(-along.y, along.x)
            let limit = (hole[i] * outward).sum()
            let outside = cut(rest, along: -outward, at: -limit)
            // Rounding can leave slivers of a hundredth of a square millimetre.
            if outside.count >= 3, area(outside) > 1e-8 { pieces.append(outside) }
            rest = cut(rest, along: outward, at: limit)
            if rest.count < 3 { break }
        }
        return pieces
    }

    mutating func center() {
        right = 0
        up = 0
        rotation = 0
        fill = 1
    }
}

/// The part of the picture to show, as triangles. All places are in metres from
/// the picture's middle.
struct PictureShape: Equatable {
    /// Where each corner is drawn.
    var corners: [SIMD2<Float>] = []
    /// Which place of the picture shows there.
    var spots: [SIMD2<Float>] = []
    var triangles: [UInt32] = []

    init() {}

    /// A flat part without dents, counter-clockwise.
    init(_ part: [SIMD2<Float>]) { add(part, showing: part) }

    mutating func add(_ part: [SIMD2<Float>], showing places: [SIMD2<Float>]) {
        guard part.count >= 3 else { return }
        let first = UInt32(corners.count)
        corners += part
        spots += places
        // There are no dents, so triangles from the first corner fill it.
        for i in 1..<UInt32(part.count - 1) { triangles += [first, first + i, first + i + 1] }
    }

    /// Whether nobody could see the difference.
    func looksLike(_ other: PictureShape) -> Bool {
        triangles == other.triangles && spots == other.spots
            && zip(corners, other.corners).allSatisfy { abs($0.x - $1.x) < 0.0003 && abs($0.y - $1.y) < 0.0003 }
    }
}

/// Which parts of the picture to leave out because a hand is in front of them.
struct MaskPicture: Equatable {
    var width = 128
    var height: Int
    /// Row by row from the top left. 255 shows the picture, 0 hides it.
    var pixels: [UInt8]

    /// Leaves out a pen. ARKit already leaves out the hand by itself.
    /// - Parameter shift: how far the pen has moved since `cover` was made.
    init(
        cover: [Float], shift: SIMD2<Float> = .zero, pageWidth: Float, pageHeight: Float,
        layout: PictureLayout, pictureSize: (width: Float, height: Float)
    ) {
        width = 256
        height = min(512, max(8, Int(256 * pictureSize.height / pictureSize.width)))
        pixels = [UInt8](repeating: 255, count: width * height)
        let soft = Self.blurred(cover, times: 1)

        // Only the part around the pen has to be drawn.
        let columns = HandMask.columns
        var (first, last, top, bottom) = (columns, -1, HandMask.rows, -1)
        for i in soft.indices where soft[i] > 0 {
            first = min(first, i % columns); last = max(last, i % columns)
            top = min(top, i / columns); bottom = max(bottom, i / columns)
        }
        guard last >= first else { return }

        let cosine = Float(cos(Double(layout.rotation)))
        let sine = Float(sin(Double(layout.rotation)))
        for row in 0..<height {
            let y = (0.5 - (Float(row) + 0.5) / Float(height)) * pictureSize.height
            for column in 0..<width {
                let x = ((Float(column) + 0.5) / Float(width) - 0.5) * pictureSize.width
                let right = x * cosine - y * sine + layout.right - shift.x
                let up = x * sine + y * cosine + layout.up - shift.y
                let squareColumn = (right / pageWidth + 0.5) * Float(HandMask.columns) - 0.5
                let squareRow = (0.5 - up / pageHeight) * Float(HandMask.rows) - 0.5
                guard squareColumn > Float(first - 1), squareColumn < Float(last + 1),
                      squareRow > Float(top - 1), squareRow < Float(bottom + 1) else { continue }

                // Rounds off the squares' corners, so the edge is smooth and soft.
                let share = min(1, max(0, (Self.coverage(soft, column: squareColumn, row: squareRow) - 0.1) / 0.6))
                pixels[row * width + column] = UInt8(255 * (1 - share * share * (3 - 2 * share)))
            }
        }
    }

    /// The mask is made for the page (or the watched part of the wall). This
    /// carries it over to the picture, which can lie anywhere on it.
    init(
        isCovered: [Bool],
        pageWidth: Float,
        pageHeight: Float,
        layout: PictureLayout,
        pictureSize: (width: Float, height: Float)
    ) {
        height = min(512, max(8, Int(Float(width) * pictureSize.height / pictureSize.width)))
        pixels = []
        pixels.reserveCapacity(width * height)

        let cosine = Float(cos(Double(layout.rotation)))
        let sine = Float(sin(Double(layout.rotation)))
        let soft = Self.withSoftEdges(isCovered)

        for row in 0..<height {
            for column in 0..<width {
                // From the picture's own directions to the page's.
                let x = ((Float(column) + 0.5) / Float(width) - 0.5) * pictureSize.width
                let y = (0.5 - (Float(row) + 0.5) / Float(height)) * pictureSize.height
                let right = x * cosine - y * sine + layout.right
                let up = x * sine + y * cosine + layout.up

                let covered = Self.coverage(
                    soft,
                    column: (right / pageWidth + 0.5) * Float(HandMask.columns) - 0.5,
                    row: (0.5 - up / pageHeight) * Float(HandMask.rows) - 0.5
                )
                pixels.append(UInt8(255 * (1 - covered)))
            }
        }
    }

    /// Rounds off the stairs between the squares, and fades the picture in over
    /// a few of them.
    private static func withSoftEdges(_ isCovered: [Bool]) -> [Float] {
        let values = blurred(isCovered.map { $0 ? 1 : 0 }, times: 2)
        // A little outside the hand, so that no colour is left on the skin.
        return values.map { value in
            let share = min(1, max(0, (value - 0.05) / 0.55))
            return share * share * (3 - 2 * share)
        }
    }

    /// The average of three neighbours in both directions.
    private static func blurred(_ start: [Float], times: Int) -> [Float] {
        let (columns, rows) = (HandMask.columns, HandMask.rows)
        var values = start
        guard start.contains(where: { $0 > 0 }) else { return values }

        for _ in 0..<times {
            for (step, isInside) in [(1, { (i: Int) in i % columns > 0 && i % columns < columns - 1 }),
                                     (columns, { (i: Int) in i >= columns && i < columns * (rows - 1) })] {
                let old = values
                for i in values.indices where isInside(i) {
                    values[i] = (old[i - step] + old[i] + old[i + step]) / 3
                }
            }
        }
        return values
    }

    /// Mixes the four squares around a place.
    private static func coverage(_ covered: [Float], column: Float, row: Float) -> Float {
        guard column > -1, row > -1,
              column < Float(HandMask.columns), row < Float(HandMask.rows) else { return 0 }

        let left = Int(column.rounded(.down))
        let top = Int(row.rounded(.down))
        func value(_ column: Int, _ row: Int) -> Float {
            guard column >= 0, row >= 0, column < HandMask.columns, row < HandMask.rows else { return 0 }
            return covered[row * HandMask.columns + column]
        }
        let mixX = column - Float(left)
        let mixY = row - Float(top)
        let upper = value(left, top) * (1 - mixX) + value(left + 1, top) * mixX
        let lower = value(left, top + 1) * (1 - mixX) + value(left + 1, top + 1) * mixX
        return upper * (1 - mixY) + lower * mixY
    }
}
