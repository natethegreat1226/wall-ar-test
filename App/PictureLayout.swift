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
    static let width = 128
    var height: Int
    /// Row by row from the top left. 255 shows the picture, 0 hides it.
    var pixels: [UInt8]

    /// The mask is made for the page (or the watched part of the wall). This
    /// carries it over to the picture, which can lie anywhere on it.
    init(
        isCovered: [Bool],
        pageWidth: Float,
        pageHeight: Float,
        layout: PictureLayout,
        pictureSize: (width: Float, height: Float)
    ) {
        height = min(512, max(8, Int(Float(Self.width) * pictureSize.height / pictureSize.width)))
        pixels = []
        pixels.reserveCapacity(Self.width * height)

        let cosine = Float(cos(Double(layout.rotation)))
        let sine = Float(sin(Double(layout.rotation)))

        for row in 0..<height {
            for column in 0..<Self.width {
                // From the picture's own directions to the page's.
                let x = ((Float(column) + 0.5) / Float(Self.width) - 0.5) * pictureSize.width
                let y = (0.5 - (Float(row) + 0.5) / Float(height)) * pictureSize.height
                let right = x * cosine - y * sine + layout.right
                let up = x * sine + y * cosine + layout.up

                let covered = Self.coverage(
                    isCovered,
                    column: (right / pageWidth + 0.5) * Float(HandMask.columns) - 0.5,
                    row: (0.5 - up / pageHeight) * Float(HandMask.rows) - 0.5
                )
                pixels.append(UInt8(255 * (1 - covered)))
            }
        }
    }

    /// Mixes the four squares around a place, which makes a soft edge.
    private static func coverage(_ isCovered: [Bool], column: Float, row: Float) -> Float {
        guard column > -1, row > -1,
              column < Float(HandMask.columns), row < Float(HandMask.rows) else { return 0 }

        let left = Int(column.rounded(.down))
        let top = Int(row.rounded(.down))
        func value(_ column: Int, _ row: Int) -> Float {
            guard column >= 0, row >= 0, column < HandMask.columns, row < HandMask.rows else { return 0 }
            return isCovered[row * HandMask.columns + column] ? 1 : 0
        }
        let mixX = column - Float(left)
        let mixY = row - Float(top)
        let upper = value(left, top) * (1 - mixX) + value(left + 1, top) * mixX
        let lower = value(left, top + 1) * (1 - mixX) + value(left + 1, top + 1) * mixX
        return upper * (1 - mixY) + lower * mixY
    }
}
