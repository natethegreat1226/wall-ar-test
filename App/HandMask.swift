import Foundation

/// A colour camera picture as the iPhone delivers it: brightness for every
/// pixel, and colour (blue and red parts, side by side) for every second one.
struct ColorImage {
    var gray: GrayImage
    var colors: UnsafePointer<UInt8>
    var colorBytesPerRow: Int
}

/// Finds hands, pens and anything else that lies on top of the page by its colour,
/// without Apple's people detection. For iPhones that don't have it, and for the
/// mask setting "Ours".
///
/// It remembers how every small square of the page looks. A square that
/// suddenly has another colour is covered. These rules keep it honest, and all
/// of them come from real recordings made with the web version of this app:
/// - A shadow makes paper darker and shifts its colour a little. It doesn't count.
/// - Glare makes paper brighter. It doesn't count either.
/// - Pen and pencil lines are thin, and hands are not.
/// - A hand reaches in from outside. A patch in the middle of the page that
///   stays put is a drawing, and is soon learned as part of the page.
struct HandMask {
    /// The page is divided into this many squares.
    static let columns = 108
    static let rows = 144
    private static let count = columns * rows

    /// For every square, row by row from the top left: is something on it?
    private(set) var isCovered = [Bool](repeating: false, count: count)

    /// The share of the page that is covered, from 0 to 1.
    var coveredShare: Float {
        Float(isCovered.lazy.filter { $0 }.count) / Float(Self.count)
    }

    /// Brightness, and how blue and red a colour is compared with its brightness.
    struct Tone {
        var brightness: Float
        var blue: Float
        var red: Float

        func colorDistance(to other: Tone) -> Float {
            let blueDifference = blue - other.blue
            let redDifference = red - other.red
            return (blueDifference * blueDifference + redDifference * redDifference).squareRoot()
        }
    }

    /// How bare paper looks. Known from the first look on.
    private var paper: Tone?
    /// How each square looks without anything on it.
    private var known: [Tone] = []
    /// For covered squares: how they looked when they last changed, and when.
    private var lastBrightness = [Float](repeating: 0, count: count)
    private var unchangedSince = [Double](repeating: 0, count: count)

    /// How the light changed since the page was learned. The camera adjusts its
    /// brightness and colours all the time.
    private var light = Tone(brightness: 1, blue: 0, red: 0)

    private enum Limits {
        /// Paper in a shadow stays brighter than this share of bare paper.
        static let shadow: Float = 0.4
        /// A colour closer to paper than this is paper.
        static let paperColor: Float = 0.075
        /// A colour further from the remembered one than this is something else.
        static let otherColor: Float = 0.085
        /// Something darker than this share of what was there is something else.
        static let otherBrightness: Float = 0.4
        static let learningSpeed: Float = 0.08
        /// The page isn't judged by its own light when more than this is covered.
        static let mostCovered: Float = 0.5
        /// The share of the page that must be in the picture to learn it.
        static let visibleToStart: Float = 0.7
        /// Smaller patches are ignored, as a share of the page.
        static let smallestPatch: Float = 0.002
        /// Seconds until something that lies still counts as part of the page.
        static let stillTimeAtRim: Double = 12
        static let stillTimeInside: Double = 1.2
        /// The same for skin that reaches in from outside: a hand that rests on
        /// the page stays a hand.
        static let stillTimeOfSkin: Double = 600
        /// Skin is this much redder than paper, also in a shadow.
        static let redOfSkin: Float = 0.095
    }

    /// Looks at the page in a new picture. `time` is in seconds.
    mutating func update(page: Page, image: ColorImage, camera: CameraView, time: Double) {
        let tones = Self.readSquares(page: page, image: image, camera: camera)
        let isFirstLook = paper == nil
        if isFirstLook {
            // Don't learn the page from a corner of it.
            let visible = tones.lazy.filter { $0 != nil }.count
            guard Float(visible) > Limits.visibleToStart * Float(Self.count) else { return }

            let bare = paperTone(tones)
            paper = bare
            known = [Tone](repeating: bare, count: Self.count)
        }
        guard let paper else { return }

        if coveredShare < Limits.mostCovered {
            light = lightChange(tones)
        }
        let isDifferent = tones.indices.map { i in
            tones[i].map { isSomethingElse(withoutLightChange($0), known: known[i], paper: paper) } ?? false
        }
        let candidates = withoutThinLines(isDifferent)
        isCovered = coveredPatches(candidates, tones: tones, isFirstLook: isFirstLook, time: time)
        learn(tones, isDifferent: isDifferent, isFirstLook: isFirstLook)
    }

    /// Finds the squares where Apple's people detection sees somebody.
    /// - Parameter people: a small picture of what the camera sees, bright where a person is.
    static func squares(
        on page: Page,
        coveredIn people: GrayImage,
        imageSize: Pixel,
        camera: CameraView
    ) -> [Bool] {
        let scale = Pixel(Float(people.width), Float(people.height)) / imageSize
        var result = [Bool](repeating: false, count: count)
        let start = page.corners[0]
        let toRight = (page.corners[1] - start) / Float(columns)
        let toBottom = (page.corners[3] - start) / Float(rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let place = start + toRight * (Float(column) + 0.5) + toBottom * (Float(row) + 0.5)
                if let pixel = camera.pixel(of: place), let value = people.brightness(at: pixel * scale) {
                    result[row * columns + column] = value > 127
                }
            }
        }
        return result
    }

    // MARK: - Reading the picture

    /// Reads the colour of every square. Nil is outside the picture.
    static func readSquares(page: Page, image: ColorImage, camera: CameraView) -> [Tone?] {
        // The page is flat, so a square's place in the picture follows from
        // three vectors that only need to be worked out once.
        func inCamera(_ direction: Vector) -> Vector {
            Vector(
                dot(direction, camera.right) * camera.focalLength.x,
                dot(direction, camera.down) * camera.focalLength.y,
                dot(direction, camera.forward)
            )
        }
        let corners = page.corners
        let start = inCamera(corners[0] - camera.position)
        let toRight = inCamera(corners[1] - corners[0]) / Float(columns)
        let toBottom = inCamera(corners[3] - corners[0]) / Float(rows)

        // Four pixels in every square.
        let parts: [(Float, Float)] = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]
        let gray = image.gray
        var result = [Tone?](repeating: nil, count: count)

        for row in 0..<rows {
            for column in 0..<columns {
                var sum = SIMD3<Float>.zero
                var count: Float = 0
                for (partX, partY) in parts {
                    let place = start
                        + toRight * (Float(column) + partX)
                        + toBottom * (Float(row) + partY)
                    guard place.z > 0.01 else { continue }

                    let x = place.x / place.z + camera.opticalCenter.x
                    let y = place.y / place.z + camera.opticalCenter.y
                    guard x >= 0, y >= 0, x < Float(gray.width), y < Float(gray.height) else { continue }

                    let brightness = gray.pixels[Int(y) * gray.bytesPerRow + Int(x)]
                    let color = image.colors + (Int(y) / 2) * image.colorBytesPerRow + (Int(x) / 2) * 2
                    sum += SIMD3(Float(brightness), Float(color[0]) - 128, Float(color[1]) - 128)
                    count += 1
                }
                guard count > 0 else { continue }

                let mean = sum / count
                // Divided by the brightness, a colour stays the same in weak light.
                result[row * columns + column] = Tone(
                    brightness: mean.x,
                    blue: 1.772 * mean.y / (mean.x + 20),
                    red: 1.402 * mean.z / (mean.x + 20)
                )
            }
        }
        return result
    }

    /// The colour of bare paper: what the brighter half of the page has in common.
    private func paperTone(_ tones: [Tone?]) -> Tone {
        let seen = tones.compactMap { $0 }.sorted { $0.brightness < $1.brightness }
        let bright = seen[(seen.count / 2)...]
        return Tone(
            brightness: middle(bright.map(\.brightness)) ?? 200,
            blue: middle(bright.map(\.blue)) ?? 0,
            red: middle(bright.map(\.red)) ?? 0
        )
    }

    private func lightChange(_ tones: [Tone?]) -> Tone {
        var brightness: [Float] = []
        var blue: [Float] = []
        var red: [Float] = []
        for i in stride(from: 0, to: Self.count, by: 5) where !isCovered[i] {
            guard let tone = tones[i] else { continue }
            brightness.append(tone.brightness / max(8, known[i].brightness))
            blue.append(tone.blue - known[i].blue)
            red.append(tone.red - known[i].red)
        }
        return Tone(
            brightness: max(0.1, middle(brightness) ?? 1),
            blue: middle(blue) ?? 0,
            red: middle(red) ?? 0
        )
    }

    private func withoutLightChange(_ tone: Tone) -> Tone {
        Tone(
            brightness: tone.brightness / light.brightness,
            blue: tone.blue - light.blue,
            red: tone.red - light.red
        )
    }

    private func middle(_ values: [Float]) -> Float? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }

    // MARK: - Finding what lies on the page

    private func isSomethingElse(_ tone: Tone, known: Tone, paper: Tone) -> Bool {
        let share = tone.brightness / max(8, paper.brightness)
        let distance = tone.colorDistance(to: paper)

        let isPaper = distance < Limits.paperColor && share > Limits.shadow
        // A shadow takes away one lamp and leaves another, so paper can turn
        // warmer or cooler. Skin is darker or clearly redder.
        let isColoredShadow = share > 0.6 && distance < 0.2 && tone.red - paper.red < Limits.redOfSkin
        let isGlare = share > 1.03
        if isPaper || isColoredShadow || isGlare { return false }

        return tone.colorDistance(to: known) > Limits.otherColor
            || tone.brightness / max(8, known.brightness) < Limits.otherBrightness
    }

    /// Keeps only places where most of the 5 by 5 squares around are different too.
    private func withoutThinLines(_ isDifferent: [Bool]) -> [Bool] {
        // sums[row][column] counts everything above and to the left, so the
        // count in any rectangle takes only four numbers.
        let width = Self.columns + 1
        var sums = [Int](repeating: 0, count: width * (Self.rows + 1))
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                sums[(row + 1) * width + column + 1] =
                    (isDifferent[row * Self.columns + column] ? 1 : 0)
                    + sums[row * width + column + 1]
                    + sums[(row + 1) * width + column]
                    - sums[row * width + column]
            }
        }

        var result = [Bool](repeating: false, count: Self.count)
        for row in 0..<Self.rows {
            for column in 0..<Self.columns where isDifferent[row * Self.columns + column] {
                let (left, right) = (max(0, column - 2), min(Self.columns, column + 3))
                let (top, bottom) = (max(0, row - 2), min(Self.rows, row + 3))
                let count = sums[bottom * width + right] - sums[top * width + right]
                    - sums[bottom * width + left] + sums[top * width + left]
                guard Float(count) > 0.6 * Float((right - left) * (bottom - top)) else { continue }

                // Give back the edge that this rule takes away.
                forEachNeighbour(row, column, reach: 2) { neighbour, distance in
                    if isDifferent[neighbour] || distance < 2 {
                        result[neighbour] = true
                    }
                }
            }
        }
        return result
    }

    /// Judges connected patches one at a time.
    private mutating func coveredPatches(
        _ candidates: [Bool],
        tones: [Tone?],
        isFirstLook: Bool,
        time: Double
    ) -> [Bool] {
        var result = [Bool](repeating: false, count: Self.count)
        var wasVisited = result

        for start in 0..<Self.count where candidates[start] && !wasVisited[start] {
            var patch = [start]
            var touchesRim = false
            var next = 0
            wasVisited[start] = true

            while next < patch.count {
                let square = patch[next]
                let row = square / Self.columns
                let column = square % Self.columns
                next += 1
                if row < 2 || column < 2 || row > Self.rows - 3 || column > Self.columns - 3
                    || tones[square] == nil {
                    touchesRim = true
                }
                forEachNeighbour(row, column, reach: 1) { neighbour, distance in
                    if distance == 1, candidates[neighbour], !wasVisited[neighbour] {
                        wasVisited[neighbour] = true
                        patch.append(neighbour)
                    }
                }
            }

            let isTiny = Float(patch.count) < Limits.smallestPatch * Float(Self.count)
            // On the first look, a patch inside the page belongs to the page.
            if isTiny || (isFirstLook && !touchesRim) { continue }

            let stillTime = touchesRim ? Limits.stillTimeAtRim : Limits.stillTimeInside
            for square in patch {
                guard let tone = tones[square] else { continue }
                let change = abs(tone.brightness - lastBrightness[square])
                if !isCovered[square] || change > 0.05 * tone.brightness + 3 {
                    lastBrightness[square] = tone.brightness
                    unchangedSince[square] = time
                }
                let isSkin = touchesRim && withoutLightChange(tone).red - (paper?.red ?? 0) > Limits.redOfSkin
                if time - unchangedSince[square] > (isSkin ? Limits.stillTimeOfSkin : stillTime) {
                    known[square] = withoutLightChange(tone)
                } else {
                    result[square] = true
                }
            }
        }
        return result
    }

    private mutating func learn(_ tones: [Tone?], isDifferent: [Bool], isFirstLook: Bool) {
        for i in 0..<Self.count where !isCovered[i] {
            guard let tone = tones[i] else { continue }

            let now = withoutLightChange(tone)
            let speed = isFirstLook ? 1 : (isDifferent[i] ? Limits.learningSpeed / 8 : Limits.learningSpeed)
            known[i].brightness += (now.brightness - known[i].brightness) * speed
            known[i].blue += (now.blue - known[i].blue) * speed
            known[i].red += (now.red - known[i].red) * speed
        }
    }

    /// Visits the squares around one square, with their distance in steps.
    private func forEachNeighbour(
        _ row: Int,
        _ column: Int,
        reach: Int,
        action: (_ square: Int, _ distance: Int) -> Void
    ) {
        for y in max(0, row - reach)...min(Self.rows - 1, row + reach) {
            for x in max(0, column - reach)...min(Self.columns - 1, column + reach) {
                action(y * Self.columns + x, abs(x - column) + abs(y - row))
            }
        }
    }
}

/// Our own mask for the whole hand and its pen, without Apple's detection.
struct ColorMask {
    private var hand = HandMask()
    private var finder = PenFinder()

    /// Where something lies on the page.
    var isCovered: [Bool] { hand.isCovered }
    /// How much of each square hides the picture, from 0 to 1. PenFinder adds the
    /// parts of a pen that have hardly any colour, such as a tip of grey metal.
    private(set) var cover = [Float](repeating: 0, count: HandMask.columns * HandMask.rows)

    mutating func update(page: Page, image: ColorImage, camera: CameraView, time: Double) {
        hand.update(page: page, image: image, camera: camera, time: time)
        finder.update(page: page, image: image, camera: camera, people: hand.isCovered, time: time)
        cover = zip(hand.isCovered, finder.cover).map { $0 ? 1 : $1 }
    }
}
