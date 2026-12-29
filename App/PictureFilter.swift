import Foundation

/// A picture in memory: red, green, blue and alpha for every pixel, row by row
/// from the top left. The colours are not multiplied by the alpha.
struct FilterImage: Equatable {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    var pixelCount: Int { width * height }

    /// False when the number of bytes doesn't fit the size.
    var isUsable: Bool {
        width > 0 && height > 0 && pixels.count == pixelCount * 4
    }

    /// The colour of one pixel, from 0 to 255.
    fileprivate func color(at pixel: Int) -> SIMD3<Double> {
        SIMD3(Double(pixels[pixel * 4]), Double(pixels[pixel * 4 + 1]), Double(pixels[pixel * 4 + 2]))
    }

    /// True when a pixel is more solid than see-through.
    fileprivate func isSolid(at pixel: Int) -> Bool {
        pixels[pixel * 4 + 3] > 127
    }
}

/// Makes a picture easier to trace.
///
/// All steps follow the size of the picture, but a small picture has too few
/// pixels for fine lines. Scale it first, up or down, so that its longer side is
/// about 1500 pixels for `drawing` and 1300 for `outline`. Below about 800
/// pixels, `outline` can come out empty.
struct PictureFilter: Equatable, Codable {
    enum Style: String, CaseIterable, Codable {
        /// The picture as it is.
        case original = "Photo"
        case gray = "Gray"
        /// Only the ink of a drawing. The paper becomes see-through.
        case drawing = "Drawing"
        /// The outlines of what a photo shows, on a see-through background.
        case outline = "Lines"
        /// A few flat grays, as artists do before shading.
        case tones = "Tones"

        var hasLines: Bool { self == .drawing || self == .outline }
    }

    var style = Style.original
    /// How many fine lines are kept, from 1 to 100.
    var detail: Float = 50
    /// How bold the lines are, from 1 to 8. Lines are drawn again with an even
    /// pen up to 5. Number 6 keeps their own width, 7 and 8 make them bolder.
    var thickness = 3
    var inkColor = SIMD3<UInt8>(200, 30, 180)
    var toneCount = 4
    var removesBackground = false
    /// How different from the background a colour may be and still be removed, from 0 to 100.
    var backgroundAmount: Float = 35

    func apply(to image: FilterImage) -> FilterImage {
        guard image.isUsable else { return image }

        // The background goes first, so that it leaves no lines or tones behind.
        let picture = removesBackground
            ? BackgroundRemover(amount: Double(backgroundAmount)).apply(to: image)
            : image

        switch style {
        case .original: return picture
        case .gray: return grayPicture(picture)
        case .drawing: return inkPicture(drawingStrokes(picture))
        case .outline: return inkPicture(outlineStrokes(picture))
        case .tones: return tonePicture(picture)
        }
    }

    // MARK: - Gray

    private func grayPicture(_ picture: FilterImage) -> FilterImage {
        var result = picture
        for pixel in 0..<picture.pixelCount {
            let gray = byte(PixelMap.brightness(of: picture.color(at: pixel)))
            result.setGray(gray, at: pixel)
        }
        return result
    }

    // MARK: - Lines

    /// The filters were tuned on pictures this large. Bigger pictures need
    /// bigger steps by the same factor.
    private func scale(of picture: FilterImage) -> Double {
        Double(max(picture.width, picture.height)) / 560
    }

    /// The detail setting from 0 to 1.
    private var detailShare: Double {
        Double(min(100, max(1, detail))) / 100
    }

    /// Ink is whatever is darker than the paper around it. Comparing with the
    /// surroundings makes this work in a photo with uneven light too.
    private func drawingStrokes(_ picture: FilterImage) -> PixelMap {
        let scale = scale(of: picture)
        let brightness = PixelMap(brightnessOf: picture).blurred(by: 0.8 * max(1, scale * 0.6))
        let surroundings = brightness.averaged(radius: rounded(20 * scale))
        let faintestInk = Float(0.17 * pow(0.12, detailShare))

        let strokes = surroundings.combined(with: brightness) { around, here in
            limitedToOne((around - here - faintestInk) / (faintestInk * 0.6))
        }
        return finished(strokes, scale: scale)
    }

    /// Outlines are on the dark side of an edge. There, a slightly blurred
    /// picture is darker than a more blurred one.
    private func outlineStrokes(_ picture: FilterImage) -> PixelMap {
        let scale = scale(of: picture)
        var brightness = PixelMap(brightnessOf: picture)
        for _ in 0..<2 {
            brightness = brightness.withoutTexture(
                radius: rounded(3 * scale),
                strength: Float(0.006 * pow(0.2, detailShare))
            )
        }

        let blur = scale * (1.6 - 0.9 * detailShare)
        let slightlyBlurred = brightness.blurred(by: blur)
        let moreBlurred = brightness.blurred(by: blur * 1.8)
        let weakestEdge = Float(0.03 * pow(0.05, detailShare))

        let strokes = moreBlurred.combined(with: slightlyBlurred) { more, slightly in
            limitedToOne((more - slightly - weakestEdge) / weakestEdge)
        }
        return finished(strokes, scale: scale)
    }

    /// Drops specks and gives the strokes the chosen thickness.
    private func finished(_ strokes: PixelMap, scale: Double) -> PixelMap {
        let smallestStroke = scale * scale * 220 * pow(0.06, detailShare)
        let cleaned = strokes.withoutSpecks(smallerThan: smallestStroke)

        let penRadii = [0.28, 0.42, 0.6, 0.82, 1.1]
        let thickness = min(8, max(1, thickness))
        if thickness <= penRadii.count {
            return PixelMap(
                width: cleaned.width,
                height: cleaned.height,
                pointsDrawn: cleaned.centerLines(),
                penRadius: scale * penRadii[thickness - 1]
            )
        }
        if thickness == 6 {
            return cleaned
        }
        return cleaned.widened(by: max(1, rounded(Double(thickness - 6) * 0.6 * scale)))
    }

    /// Paints the strokes with ink and leaves the rest see-through.
    private func inkPicture(_ strokes: PixelMap) -> FilterImage {
        var pixels = [UInt8](repeating: 0, count: strokes.values.count * 4)
        for (pixel, stroke) in strokes.values.enumerated() {
            pixels[pixel * 4] = inkColor.x
            pixels[pixel * 4 + 1] = inkColor.y
            pixels[pixel * 4 + 2] = inkColor.z
            pixels[pixel * 4 + 3] = byte(255 * Double(stroke))
        }
        return FilterImage(width: strokes.width, height: strokes.height, pixels: pixels)
    }

    // MARK: - Tones

    private func tonePicture(_ picture: FilterImage) -> FilterImage {
        let scale = scale(of: picture)
        // Without texture, the tones become calm areas instead of confetti.
        let brightness = PixelMap(brightnessOf: picture)
            .withoutTexture(radius: rounded(3 * scale), strength: 0.006)
            .blurred(by: 1.2 * scale)

        let levels = toneLevels(brightness, picture: picture)
        var result = picture
        for pixel in 0..<picture.pixelCount {
            let level = nearestLevel(to: Double(brightness.values[pixel]) * 255, in: levels)
            result.setGray(grayForLevel(level, of: levels.count), at: pixel)
        }
        return result
    }

    /// The tones are spread evenly from nearly black to nearly white, so that
    /// they are easy to tell apart even in a picture with little contrast.
    private func grayForLevel(_ level: Int, of count: Int) -> UInt8 {
        guard count > 1 else { return 128 }
        return UInt8(rounded(20 + 215 * Double(level) / Double(count - 1)))
    }

    /// Finds the brightness levels that fit this picture best, from dark to
    /// light (k-means on the histogram).
    private func toneLevels(_ brightness: PixelMap, picture: FilterImage) -> [Double] {
        var histogram = [Double](repeating: 0, count: 256)
        for pixel in 0..<picture.pixelCount where picture.isSolid(at: pixel) {
            histogram[min(255, max(0, Int(brightness.values[pixel] * 255)))] += 1
        }

        var levels = evenlyFilledLevels(histogram)
        for _ in 0..<30 {
            var sums = [Double](repeating: 0, count: levels.count)
            var counts = sums
            for (value, count) in histogram.enumerated() {
                let level = nearestLevel(to: Double(value), in: levels)
                sums[level] += count * Double(value)
                counts[level] += count
            }
            for level in levels.indices where counts[level] > 0 {
                levels[level] = sums[level] / counts[level]
            }
        }
        return levels.sorted()
    }

    /// A first guess: levels that each stand for the same number of pixels.
    private func evenlyFilledLevels(_ histogram: [Double]) -> [Double] {
        let wantedCount = min(256, max(1, toneCount))
        let total = histogram.reduce(0, +)
        var levels: [Double] = []
        var countSoFar = 0.0
        for (value, count) in histogram.enumerated() {
            countSoFar += count
            while levels.count < wantedCount,
                  countSoFar >= total * (Double(levels.count) + 0.5) / Double(wantedCount) {
                levels.append(Double(value))
            }
        }
        return levels
    }

    private func nearestLevel(to value: Double, in levels: [Double]) -> Int {
        var nearest = 0
        for level in levels.indices where abs(levels[level] - value) < abs(levels[nearest] - value) {
            nearest = level
        }
        return nearest
    }
}

// MARK: - Removing the background

/// Clears what surrounds the subject: everything that is joined to the
/// picture's rim and has a colour like the rim's own colours.
private struct BackgroundRemover {
    /// From 0 to 100.
    var amount: Double

    private static let colorCount = 6

    func apply(to picture: FilterImage) -> FilterImage {
        // Large pictures are sampled in larger steps.
        let step = max(1, rounded(Double(max(picture.width, picture.height)) / 400))
        let samples = rimColors(picture, step: step)
        guard !samples.isEmpty else { return picture }

        let isBackground = backgroundPixels(picture, colors: mainColors(samples))
        let subject = PixelMap(
            width: picture.width,
            height: picture.height,
            values: isBackground.map { $0 ? 0 : 1 }
        )
        let softSubject = subject
            .withoutSpecks(smallerThan: Double(picture.pixelCount) * 0.0008)
            .averaged(radius: step)

        var result = picture
        for pixel in 0..<picture.pixelCount {
            // Starts just inside the soft edge, so no rim of background is left.
            let visibleShare = limitedToOne((softSubject.values[pixel] - 0.45) * 2.2)
            let alpha = Double(picture.pixels[pixel * 4 + 3]) * Double(visibleShare)
            result.pixels[pixel * 4 + 3] = UInt8(rounded(alpha))
        }
        return result
    }

    /// Reads colours along the rim and along a second line a little further in.
    private func rimColors(_ picture: FilterImage, step: Int) -> [SIMD3<Double>] {
        let (lastColumn, lastRow) = (picture.width - 1, picture.height - 1)
        let inset = 3 * step
        var colors: [SIMD3<Double>] = []

        func addColor(_ column: Int, _ row: Int) {
            let pixel = row * picture.width + column
            if picture.isSolid(at: pixel) {
                colors.append(picture.color(at: pixel))
            }
        }
        for column in stride(from: 0, to: picture.width, by: step) {
            for row in [0, lastRow, min(lastRow, inset), max(0, lastRow - inset)] {
                addColor(column, row)
            }
        }
        for row in stride(from: 0, to: picture.height, by: step) {
            for column in [0, lastColumn, min(lastColumn, inset), max(0, lastColumn - inset)] {
                addColor(column, row)
            }
        }
        return colors
    }

    /// Finds the few colours that describe all samples best (k-means).
    private func mainColors(_ samples: [SIMD3<Double>]) -> [SIMD3<Double>] {
        // Starts with colours from evenly spread places on the rim.
        var colors: [SIMD3<Double>] = []
        for index in 0..<Self.colorCount {
            let place = (Double(index) + 0.5) / Double(Self.colorCount)
            colors.append(samples[Int(place * Double(samples.count))])
        }
        for _ in 0..<12 {
            var sums = [SIMD3<Double>](repeating: .zero, count: colors.count)
            var counts = [Double](repeating: 0, count: colors.count)
            for sample in samples {
                let nearest = nearestColor(to: sample, in: colors)
                sums[nearest] += sample
                counts[nearest] += 1
            }
            for index in colors.indices where counts[index] > 0 {
                colors[index] = sums[index] / counts[index]
            }
        }
        return colors
    }

    private func nearestColor(to color: SIMD3<Double>, in colors: [SIMD3<Double>]) -> Int {
        var nearest = 0
        var smallestDifference = Double.infinity
        for (index, candidate) in colors.enumerated() {
            let difference = squaredDifference(color, candidate)
            if difference < smallestDifference {
                smallestDifference = difference
                nearest = index
            }
        }
        return nearest
    }

    /// Brightness counts for less than colour, so soft shadows go with the background.
    private func squaredDifference(_ first: SIMD3<Double>, _ second: SIMD3<Double>) -> Double {
        let difference = first - second
        let brightness = difference.sum() / 3
        let color = difference - brightness
        return (color * color).sum() + brightness * brightness * 0.9
    }

    /// Spreads from the rim inwards for as long as the colours belong to the background.
    private func backgroundPixels(_ picture: FilterImage, colors: [SIMD3<Double>]) -> [Bool] {
        let (width, height) = (picture.width, picture.height)
        let largestDifference = pow(6 + amount * 0.85, 2)
        var isBackground = [Bool](repeating: false, count: picture.pixelCount)
        var found: [Int] = []

        func visit(_ pixel: Int) {
            guard !isBackground[pixel] else { return }
            if picture.isSolid(at: pixel) {
                let color = picture.color(at: pixel)
                guard colors.contains(where: { squaredDifference(color, $0) < largestDifference }) else { return }
            }
            isBackground[pixel] = true
            found.append(pixel)
        }

        for column in 0..<width {
            visit(column)
            visit((height - 1) * width + column)
        }
        for row in 0..<height {
            visit(row * width)
            visit(row * width + width - 1)
        }
        var next = 0
        while next < found.count {
            let pixel = found[next]
            let column = pixel % width
            next += 1
            if column > 0 { visit(pixel - 1) }
            if column < width - 1 { visit(pixel + 1) }
            if pixel >= width { visit(pixel - width) }
            if pixel < picture.pixelCount - width { visit(pixel + width) }
        }
        return isBackground
    }
}

// MARK: - One number for every pixel

/// One number for every pixel, usually from 0 to 1: how bright it is, or how
/// much ink is on it.
private struct PixelMap {
    var width: Int
    var height: Int
    var values: [Float]

    init(width: Int, height: Int, values: [Float]) {
        self.width = width
        self.height = height
        self.values = values
    }

    /// Reads the brightness of a picture as if it lay on white paper.
    init(brightnessOf picture: FilterImage) {
        self.init(
            width: picture.width,
            height: picture.height,
            values: (0..<picture.pixelCount).map { pixel in
                let alpha = Double(picture.pixels[pixel * 4 + 3]) / 255
                return Float(Self.brightness(of: picture.color(at: pixel)) / 255 * alpha + 1 - alpha)
            }
        )
    }

    /// Draws points with a soft round pen. Points in a row become a line.
    init(width: Int, height: Int, pointsDrawn points: [Int], penRadius: Double) {
        self.init(width: width, height: height, values: [Float](repeating: 0, count: width * height))

        let reach = Int((penRadius + 0.5).rounded(.up))
        var penTip: [(column: Int, row: Int, ink: Float)] = []
        for row in -reach...reach {
            for column in -reach...reach {
                // The ink fades out over the last pixel, for a smooth edge.
                let distance = Double(column * column + row * row).squareRoot()
                let ink = min(1, penRadius + 0.5 - distance)
                if ink > 0 { penTip.append((column, row, Float(ink))) }
            }
        }

        for point in points {
            for dot in penTip {
                let column = point % width + dot.column
                let row = point / width + dot.row
                guard column >= 0, row >= 0, column < width, row < height else { continue }
                let pixel = row * width + column
                values[pixel] = max(values[pixel], dot.ink)
            }
        }
    }

    /// The eye sees green as brighter than red, and red as brighter than blue.
    static func brightness(of color: SIMD3<Double>) -> Double {
        0.299 * color.x + 0.587 * color.y + 0.114 * color.z
    }

    func combined(with other: PixelMap, _ combine: (Float, Float) -> Float) -> PixelMap {
        PixelMap(width: width, height: height, values: zip(values, other.values).map { combine($0, $1) })
    }

    // MARK: Smoothing

    /// Replaces each value by the average of the square around it. At the rim,
    /// only the part of the square inside the picture counts.
    func averaged(radius: Int) -> PixelMap {
        averagedAlongRows(radius: radius).averagedAlongColumns(radius: radius)
    }

    /// Slides a window along each row. Each step adds one value and drops one,
    /// so a large radius takes no longer than a small one.
    private func averagedAlongRows(radius: Int) -> PixelMap {
        var result = self
        for row in 0..<height {
            let start = row * width
            var count = min(radius, width)
            var sum = values[start..<start + count].reduce(0.0) { $0 + Double($1) }

            for column in 0..<width {
                if column + radius < width {
                    sum += Double(values[start + column + radius])
                    count += 1
                }
                if column > radius {
                    sum -= Double(values[start + column - radius - 1])
                    count -= 1
                }
                result.values[start + column] = Float(sum / Double(count))
            }
        }
        return result
    }

    /// The same for columns. It moves all columns down together, row by row,
    /// because memory is much faster to read in that order.
    private func averagedAlongColumns(radius: Int) -> PixelMap {
        var result = self
        var sums = [Double](repeating: 0, count: width)
        var count = 0

        func add(row: Int, sign: Double) {
            for column in 0..<width {
                sums[column] += sign * Double(values[row * width + column])
            }
            count += Int(sign)
        }
        for row in 0..<min(radius, height) {
            add(row: row, sign: 1)
        }
        for row in 0..<height {
            if row + radius < height { add(row: row + radius, sign: 1) }
            if row > radius { add(row: row - radius - 1, sign: -1) }
            for column in 0..<width {
                result.values[row * width + column] = Float(sums[column] / Double(count))
            }
        }
        return result
    }

    /// A soft blur. Averaging three times comes very close to a Gaussian blur
    /// and is much faster.
    func blurred(by amount: Double) -> PixelMap {
        let radius = max(1, rounded(amount * 0.87))
        return averaged(radius: radius).averaged(radius: radius).averaged(radius: radius)
    }

    /// Smooths texture such as fur and wood but keeps strong edges (a guided
    /// filter). Changes weaker than `strength` count as texture.
    func withoutTexture(radius: Int, strength: Float) -> PixelMap {
        let average = averaged(radius: radius)
        let averageSquare = combined(with: self) { $0 * $1 }.averaged(radius: radius)

        // Where the values vary a lot there is an edge, and the picture is
        // kept. Elsewhere the average takes over.
        let keptShare = averageSquare.combined(with: average) { square, mean in
            let variance = max(0, square - mean * mean)
            return variance / (variance + strength)
        }
        let filledIn = average.combined(with: keptShare) { mean, share in mean * (1 - share) }

        return combined(with: keptShare.averaged(radius: radius)) { $0 * $1 }
            .combined(with: filledIn.averaged(radius: radius)) { $0 + $1 }
    }

    // MARK: Strokes

    /// Keeps connected patches of at least `minimumSize` pixels and clears the rest.
    func withoutSpecks(smallerThan minimumSize: Double) -> PixelMap {
        let faintest: Float = 0.3
        var result = PixelMap(width: width, height: height, values: [Float](repeating: 0, count: values.count))
        var wasVisited = [Bool](repeating: false, count: values.count)
        var patch: [Int] = []

        for start in values.indices where values[start] >= faintest && !wasVisited[start] {
            patch.removeAll(keepingCapacity: true)
            patch.append(start)
            wasVisited[start] = true

            var next = 0
            while next < patch.count {
                let (row, column) = (patch[next] / width, patch[next] % width)
                next += 1
                for neighbourRow in max(0, row - 1)...min(height - 1, row + 1) {
                    for neighbourColumn in max(0, column - 1)...min(width - 1, column + 1) {
                        let neighbour = neighbourRow * width + neighbourColumn
                        if values[neighbour] >= faintest && !wasVisited[neighbour] {
                            wasVisited[neighbour] = true
                            patch.append(neighbour)
                        }
                    }
                }
            }

            if Double(patch.count) >= minimumSize {
                for pixel in patch { result.values[pixel] = values[pixel] }
            }
        }
        return result
    }

    /// Makes strokes bolder on all sides, with a slightly soft edge.
    func widened(by radius: Int) -> PixelMap {
        var alongRows = self
        for row in 0..<height {
            for column in 0..<width {
                var largest: Float = 0
                for near in max(0, column - radius)...min(width - 1, column + radius) {
                    largest = max(largest, values[row * width + near])
                }
                alongRows.values[row * width + column] = largest
            }
        }

        var result = alongRows
        for row in 0..<height {
            for near in max(0, row - radius)...min(height - 1, row + radius) {
                for column in 0..<width {
                    let pixel = row * width + column
                    result.values[pixel] = max(result.values[pixel], alongRows.values[near * width + column])
                }
            }
        }
        return result.averaged(radius: 1)
    }

    /// Thins every stroke to a line of single pixels along its middle, and
    /// returns those pixels.
    ///
    /// This is the method of Zhang and Suen: it peels pixels off the rim until
    /// nothing more can go without breaking a line. Two kinds of rounds take
    /// turns, each peeling from two sides, so that the line stays in the middle.
    func centerLines() -> [Int] {
        var isInk = [Bool](repeating: false, count: values.count)
        var line: [Int] = []
        // Pixels on the rim of the picture lack neighbours and are left out.
        for row in stride(from: 1, to: height - 1, by: 1) {
            for column in stride(from: 1, to: width - 1, by: 1) {
                let pixel = row * width + column
                if values[pixel] >= 0.4 {
                    isInk[pixel] = true
                    line.append(pixel)
                }
            }
        }

        var hasChanged = true
        while hasChanged {
            hasChanged = false
            for peelsBottomRight in [true, false] {
                var kept: [Int] = []
                var peeled: [Int] = []
                for pixel in line {
                    let around = InkAround(pixel, isInk: isInk, width: width)
                    if around.canPeel(fromBottomRight: peelsBottomRight) {
                        peeled.append(pixel)
                    } else {
                        kept.append(pixel)
                    }
                }
                // Only now, because all pixels of a round are judged together.
                for pixel in peeled { isInk[pixel] = false }
                if !peeled.isEmpty { hasChanged = true }
                line = kept
            }
        }
        return line
    }
}

/// Which of the eight pixels around a pixel have ink.
private struct InkAround {
    /// Clockwise, starting above the pixel.
    private var neighbours: SIMD8<UInt8>

    init(_ pixel: Int, isInk: [Bool], width: Int) {
        func ink(_ neighbour: Int) -> UInt8 { isInk[neighbour] ? 1 : 0 }
        neighbours = SIMD8(
            ink(pixel - width), ink(pixel - width + 1), ink(pixel + 1), ink(pixel + width + 1),
            ink(pixel + width), ink(pixel + width - 1), ink(pixel - 1), ink(pixel - width - 1)
        )
    }

    func canPeel(fromBottomRight: Bool) -> Bool {
        // With one neighbour it is the end of a line. With seven or more it is
        // inside a stroke.
        let count = neighbours.wrappedSum()
        guard count >= 2, count <= 6, strokeCount == 1 else { return false }

        let hasTop = neighbours[0] == 1
        let hasRight = neighbours[2] == 1
        let hasBottom = neighbours[4] == 1
        let hasLeft = neighbours[6] == 1
        if fromBottomRight {
            return !(hasTop && hasRight && hasBottom) && !(hasRight && hasBottom && hasLeft)
        }
        return !(hasTop && hasRight && hasLeft) && !(hasTop && hasBottom && hasLeft)
    }

    /// How many separate strokes meet here. If there is more than one, this
    /// pixel holds them together.
    private var strokeCount: Int {
        var count = 0
        for index in 0..<8 where neighbours[index] == 0 && neighbours[(index + 1) % 8] == 1 {
            count += 1
        }
        return count
    }
}

// MARK: - Small helpers

private extension FilterImage {
    /// Changes the colour of a pixel and keeps its alpha.
    mutating func setGray(_ gray: UInt8, at pixel: Int) {
        pixels[pixel * 4] = gray
        pixels[pixel * 4 + 1] = gray
        pixels[pixel * 4 + 2] = gray
    }
}

private func limitedToOne(_ value: Float) -> Float {
    min(1, max(0, value))
}

private func rounded(_ value: Double) -> Int {
    Int(value.rounded())
}

/// The nearest whole number from 0 to 255.
private func byte(_ value: Double) -> UInt8 {
    UInt8(min(255, max(0, value.rounded(.toNearestOrEven))))
}
