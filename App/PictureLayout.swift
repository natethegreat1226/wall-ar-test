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

    mutating func center() {
        right = 0
        up = 0
        rotation = 0
        fill = 1
    }
}

/// Which parts of the picture to leave out because a hand is in front of them.
struct MaskPicture: Equatable {
    var width = 128
    var height: Int
    /// Row by row from the top left. 255 shows the picture, 0 hides it.
    var pixels: [UInt8]

    /// Leaves out a pen. ARKit already leaves out the hand by itself.
    init(pen: PenBar, layout: PictureLayout, pictureSize: (width: Float, height: Float)) {
        width = 256
        height = min(768, max(8, Int(256 * pictureSize.height / pictureSize.width)))
        pixels = [UInt8](repeating: 255, count: width * height)

        let cosine = Float(cos(Double(layout.rotation)))
        let sine = Float(sin(Double(layout.rotation)))
        // The picture fades in from just inside the pen's edge, so the mask has
        // soft edges and hides hardly more than the pen.
        let margin: Float = -0.0005
        // At least two pixels, or the edge has stairs on a large picture.
        let edge = max(0.0025, 2 * pictureSize.width / 256)

        // Only the part around the pen has to be drawn.
        let ends = [pen.tip, pen.end].map { place -> SIMD2<Float> in
            let x = place.x - layout.right, y = place.y - layout.up
            return SIMD2((x * cosine + y * sine) / pictureSize.width + 0.5,
                         0.5 - (y * cosine - x * sine) / pictureSize.height)
        }
        let around = pen.halfWidth + margin + edge
        let reach = SIMD2(around / pictureSize.width, around / pictureSize.height)
        func range(_ a: Float, _ b: Float, _ reach: Float, _ count: Int) -> Range<Int> {
            let from = min(Float(count), max(0, (min(a, b) - reach) * Float(count)))
            let to = min(Float(count), max(0, (max(a, b) + reach) * Float(count) + 1))
            return Int(from)..<max(Int(from), Int(to))
        }
        for row in range(ends[0].y, ends[1].y, reach.y, height) {
            for column in range(ends[0].x, ends[1].x, reach.x, width) {
                let x = ((Float(column) + 0.5) / Float(width) - 0.5) * pictureSize.width
                let y = (0.5 - (Float(row) + 0.5) / Float(height)) * pictureSize.height
                let place = SIMD2(x * cosine - y * sine + layout.right, x * sine + y * cosine + layout.up)
                let share = min(1, max(0, (pen.distance(to: place) - margin) / edge))
                pixels[row * width + column] = UInt8(255 * share * share * (3 - 2 * share))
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
        let (columns, rows) = (HandMask.columns, HandMask.rows)
        var values = isCovered.map { Float($0 ? 1 : 0) }
        guard isCovered.contains(true) else { return values }

        // The average of three neighbours, twice in both directions.
        for _ in 0..<2 {
            for (step, isInside) in [(1, { (i: Int) in i % columns > 0 && i % columns < columns - 1 }),
                                     (columns, { (i: Int) in i >= columns && i < columns * (rows - 1) })] {
                let old = values
                for i in values.indices where isInside(i) {
                    values[i] = (old[i - step] + old[i] + old[i + step]) / 3
                }
            }
        }
        // A little outside the hand, so that no colour is left on the skin.
        return values.map { value in
            let share = min(1, max(0, (value - 0.05) / 0.55))
            return share * share * (3 - 2 * share)
        }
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
