import Foundation

/// The mask for a hand and the pen in it.
///
/// Apple's people detection finds the hand, but it also takes the shadows
/// between the fingers, and it doesn't know pens. This starts from Apple's hand
/// and corrects it with the colours of the page:
/// - Shadows at the hand's rim are taken away again.
/// - Whatever touches the hand and wasn't on the page before is added.
/// Without a hand it does nothing but learn the page. So a drawing, a ruler or
/// a shadow alone never makes a hole in the picture.
struct HandAndPen {
    static let columns = HandMask.columns
    static let rows = HandMask.rows
    private static let count = columns * rows

    /// For every square, row by row from the top left: is a hand or pen on it?
    private(set) var isCovered = [Bool](repeating: false, count: count)
    /// The part of it that Apple didn't see, for the developer view.
    private(set) var isAdded = [Bool](repeating: false, count: count)
    /// What Apple took for a hand, but is a shadow.
    private(set) var isShadow = [Bool](repeating: false, count: count)

    /// How each square looks without anything on it. Nil if it was never seen bare.
    private var known = [HandMask.Tone?](repeating: nil, count: count)
    /// Outside the hand: how a different square looked, and since when.
    private var waiting = [Float](repeating: -1, count: count)
    private var waitingSince = [Double](repeating: 0, count: count)
    private var light = HandMask.Tone(brightness: 1, blue: 0, red: 0)
    private var lastHand = -Double.infinity

    private enum Limits {
        /// Smaller hands are noise, as a share of the page.
        static let smallestHand = 0.003
        /// Squares this close to Apple's hand aren't learned.
        static let rim = 6
        /// Shadows are taken away up to this far inside Apple's hand, in squares.
        static let deepestShadow = 9
        static let learningSpeed: Float = 0.15
        /// Colours closer than this are the same.
        static let sameColor: Float = 0.06
        /// A shadow leaves at least this share of the light.
        static let darkestShadow: Float = 0.42
        /// The same right under the hand.
        static let darkestUnderHand: Float = 0.2
        /// A page whose colour is this close to the hand's.
        static let skinLikePage: Float = 0.07
        /// Skin is redder than the page, also in its own shadow.
        static let redOfSkin: Float = 0.05
        /// How far a pen can stick out of the hand, in metres.
        static let longestPen: Float = 0.16
        /// Seconds until something new that lies still belongs to the page. A
        /// resting pen should stay longer than that.
        static let stillTime = 6.0
        /// The same when there's no hand.
        static let stillTimeWithoutHand = 1.0
        /// Apple's detection sometimes misses a hand for a few pictures.
        static let longestGap = 0.2
        /// Smaller spots and holes are mistakes, in squares.
        static let smallestSpot = 40
    }

    mutating func update(page: Page, image: ColorImage, camera: CameraView, people: [Bool], time: Double) {
        let tones = HandMask.readSquares(page: page, image: image, camera: camera)
        let handSize = people.lazy.filter { $0 }.count
        let hasHand = Double(handSize) > Limits.smallestHand * Double(Self.count)

        guard hasHand else {
            if time - lastHand > Limits.longestGap {
                clear()
                learnWithoutHand(tones, time: time)
            }
            return
        }
        lastHand = time
        clear()
        let distance = Self.distances(to: people, most: 90)
        updateLight(tones, distance: distance)
        let bare = known.indices.map { known[$0].map(withLight) }
        let everywhere = Self.filled(bare)
        let hand = Self.typicalTone(tones, in: people)

        var isDifferent = [Bool](repeating: false, count: Self.count)
        for i in 0..<Self.count {
            guard let tone = tones[i], let page = everywhere[i] else { continue }
            // What was under the hand from the start is only a guess. That's good
            // enough for shadows, but not to add anything.
            isDifferent[i] = Self.isSomethingElse(tone, on: page, hand: hand) && (bare[i] != nil || people[i])
        }
        removeShadows(people, tones: tones, page: everywhere, hand: hand, isDifferent: isDifferent)
        addPen(people, isDifferent: isDifferent, distance: distance, page: page)
        learnAround(tones, isDifferent: isDifferent, distance: distance, time: time)
    }

    private mutating func clear() {
        isCovered = [Bool](repeating: false, count: Self.count)
        isAdded = isCovered
        isShadow = isCovered
    }

    // MARK: - The hand and the pen

    private static func isSomethingElse(_ tone: HandMask.Tone, on page: HandMask.Tone, hand: HandMask.Tone?) -> Bool {
        let share = tone.brightness / max(8, page.brightness)
        let redder = tone.red - page.red
        guard share > Limits.darkestShadow else {
            // Right under a hand it's darker still, and the light there comes
            // from the skin. A pen isn't that red, and skin is redder.
            guard let hand, share > Limits.darkestUnderHand else { return true }
            let isLitBySkin = redder > 0.015 && redder < min(0.15, 0.7 * (hand.red - page.red))
            return !(isLitBySkin && tone.blue < page.blue + 0.01)
        }
        if redder > Limits.redOfSkin { return true }
        // A shadow or glare changes the brightness, but hardly the colour.
        return tone.colorDistance(to: page) > (share < 1.15 ? Limits.sameColor : 2 * Limits.sameColor)
    }

    private mutating func removeShadows(
        _ people: [Bool], tones: [HandMask.Tone?], page: [HandMask.Tone?], hand: HandMask.Tone?, isDifferent: [Bool]
    ) {
        isCovered = people
        // On wood that looks like skin, colours can't tell the two apart.
        guard let hand, let around = Self.typicalTone(page, in: people),
              hand.colorDistance(to: around) > Limits.skinLikePage
        else { return }

        // How deep inside the hand a square is.
        let depth = Self.distances(to: people.map { !$0 }, most: Limits.deepestShadow + 1)
        var isPage = [Bool](repeating: false, count: Self.count)
        for i in 0..<Self.count where people[i] && depth[i] <= Limits.deepestShadow && !isDifferent[i] {
            guard let tone = tones[i], let page = page[i] else { continue }
            isPage[i] = tone.colorDistance(to: page) < tone.colorDistance(to: hand)
        }
        // A few squares on a hand can look like the page.
        isPage = Self.majority(isPage, reach: 1, share: 0.6)
        for i in 0..<Self.count where isPage[i] { isCovered[i] = false }
        // Spots in the shadow, and holes in the hand.
        isCovered = Self.withoutSmallSpots(isCovered)
        isCovered = Self.withoutSmallSpots(isCovered.map { !$0 }).map { !$0 }
        for i in 0..<Self.count where people[i] { isShadow[i] = !isCovered[i] }
    }

    private mutating func addPen(_ people: [Bool], isDifferent: [Bool], distance: [Int], page: Page) {
        let furthest = min(89, Int(Limits.longestPen / page.width * Float(Self.columns)))
        var isNew = isDifferent
        for i in 0..<Self.count where people[i] || distance[i] > furthest { isNew[i] = false }
        // Drawn lines are thin. A pen isn't.
        isNew = Self.majority(isNew, reach: 1, share: 0.6)

        // Only what touches the hand.
        var next: [Int] = []
        for i in 0..<Self.count where isNew[i] && distance[i] <= 2 {
            isAdded[i] = true
            next.append(i)
        }
        while let square = next.popLast() {
            Self.forEachNeighbour(square) { neighbour in
                if isNew[neighbour], !isAdded[neighbour] {
                    isAdded[neighbour] = true
                    next.append(neighbour)
                }
            }
        }
        for i in 0..<Self.count where isAdded[i] { isCovered[i] = true }
    }

    // MARK: - Learning the page

    private mutating func learnWithoutHand(_ tones: [HandMask.Tone?], time: Double) {
        updateLight(tones, distance: nil)
        for i in 0..<Self.count {
            guard let tone = tones[i] else { continue }
            // It could be a hand that Apple's detection doesn't see yet.
            if let bare = known[i].map(withLight), Self.isSomethingElse(tone, on: bare, hand: nil) {
                learnIfStill(tone, at: i, time: time, stillTime: Limits.stillTimeWithoutHand)
            } else {
                learn(tone, at: i, speed: 0.3)
                waiting[i] = -1
            }
        }
    }

    private mutating func learnAround(
        _ tones: [HandMask.Tone?], isDifferent: [Bool], distance: [Int], time: Double
    ) {
        for i in 0..<Self.count where distance[i] > Limits.rim {
            guard let tone = tones[i] else { continue }
            guard isDifferent[i] else {
                waiting[i] = -1
                // A shadow isn't how the page looks.
                if let bare = known[i].map(withLight), abs(tone.brightness / max(8, bare.brightness) - 1) > 0.1 { continue }
                learn(tone, at: i, speed: Limits.learningSpeed)
                continue
            }
            learnIfStill(tone, at: i, time: time, stillTime: Limits.stillTime)
        }
    }

    private mutating func learnIfStill(_ tone: HandMask.Tone, at square: Int, time: Double, stillTime: Double) {
        if waiting[square] < 0 || abs(tone.brightness - waiting[square]) > 0.06 * tone.brightness + 4 {
            waiting[square] = tone.brightness
            waitingSince[square] = time
        } else if time - waitingSince[square] > stillTime {
            learn(tone, at: square, speed: 1)
        }
    }

    private mutating func learn(_ tone: HandMask.Tone, at square: Int, speed: Float) {
        let now = withoutLight(tone)
        guard var old = known[square] else {
            known[square] = now
            return
        }
        old.brightness += (now.brightness - old.brightness) * speed
        old.blue += (now.blue - old.blue) * speed
        old.red += (now.red - old.red) * speed
        known[square] = old
    }

    /// The camera adjusts its brightness and colours all the time.
    private mutating func updateLight(_ tones: [HandMask.Tone?], distance: [Int]?) {
        var brightness: [Float] = [], blue: [Float] = [], red: [Float] = []
        for i in stride(from: 0, to: Self.count, by: 7) where distance.map({ $0[i] > Limits.rim }) ?? true {
            guard let tone = tones[i], let known = known[i] else { continue }
            brightness.append(tone.brightness / max(8, known.brightness))
            blue.append(tone.blue - known.blue)
            red.append(tone.red - known.red)
        }
        guard brightness.count > 100 else { return }
        func middle(_ values: [Float], _ part: Float = 0.5) -> Float { values.sorted()[Int(Float(values.count) * part)] }
        // Shadows of the arm make a part of the page darker, but none of it brighter.
        light = HandMask.Tone(
            brightness: max(0.1, middle(brightness, distance == nil ? 0.5 : 0.7)), blue: middle(blue), red: middle(red)
        )
    }

    private func withLight(_ tone: HandMask.Tone) -> HandMask.Tone {
        HandMask.Tone(brightness: tone.brightness * light.brightness, blue: tone.blue + light.blue, red: tone.red + light.red)
    }

    private func withoutLight(_ tone: HandMask.Tone) -> HandMask.Tone {
        HandMask.Tone(brightness: tone.brightness / light.brightness, blue: tone.blue - light.blue, red: tone.red - light.red)
    }

    // MARK: - Squares

    /// The middle one of all colours in the marked squares.
    private static func typicalTone(_ tones: [HandMask.Tone?], in isMarked: [Bool]) -> HandMask.Tone? {
        let marked = tones.indices.lazy.filter { isMarked[$0] }.compactMap { tones[$0] }
        guard marked.count > 20 else { return nil }
        func middle(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
        return HandMask.Tone(
            brightness: middle(marked.map(\.brightness)), blue: middle(marked.map(\.blue)), red: middle(marked.map(\.red))
        )
    }

    /// Squares never seen bare look like the nearest one that was.
    private static func filled(_ tones: [HandMask.Tone?]) -> [HandMask.Tone?] {
        guard tones.contains(where: { $0 == nil }) else { return tones }
        var result = tones
        var steps = tones.map { $0 == nil ? count : 0 }
        func take(_ from: Int, _ to: Int) {
            if steps[from] + 1 < steps[to] {
                steps[to] = steps[from] + 1
                result[to] = result[from]
            }
        }
        for i in 0..<count {
            if i % columns > 0 { take(i - 1, i) }
            if i >= columns { take(i - columns, i) }
        }
        for i in (0..<count).reversed() {
            if i % columns < columns - 1 { take(i + 1, i) }
            if i < count - columns { take(i + columns, i) }
        }
        return result
    }

    /// How many squares it is to the nearest marked one. 0 on the marked ones.
    private static func distances(to isMarked: [Bool], most: Int) -> [Int] {
        var result = isMarked.map { $0 ? 0 : most }
        // Once from the top left and once back is enough.
        for row in 0..<rows {
            for column in 0..<columns {
                let i = row * columns + column
                if column > 0 { result[i] = min(result[i], result[i - 1] + 1) }
                if row > 0 { result[i] = min(result[i], result[i - columns] + 1) }
            }
        }
        for row in (0..<rows).reversed() {
            for column in (0..<columns).reversed() {
                let i = row * columns + column
                if column < columns - 1 { result[i] = min(result[i], result[i + 1] + 1) }
                if row < rows - 1 { result[i] = min(result[i], result[i + columns] + 1) }
            }
        }
        return result
    }

    /// Keeps marked squares where most of the squares around are marked too, and
    /// their direct neighbours, which that rule would take away.
    private static func majority(_ isMarked: [Bool], reach: Int, share: Float) -> [Bool] {
        var core = [Bool](repeating: false, count: count)
        for i in 0..<count where isMarked[i] {
            let (row, column) = (i / columns, i % columns)
            var marked: Float = 0, all: Float = 0
            for y in max(0, row - reach)...min(rows - 1, row + reach) {
                for x in max(0, column - reach)...min(columns - 1, column + reach) {
                    all += 1
                    if isMarked[y * columns + x] { marked += 1 }
                }
            }
            core[i] = marked > share * all
        }
        var result = core
        for i in 0..<count where core[i] {
            forEachNeighbour(i) { if isMarked[$0] { result[$0] = true } }
        }
        return result
    }

    private static func withoutSmallSpots(_ isMarked: [Bool]) -> [Bool] {
        var result = isMarked
        var wasVisited = [Bool](repeating: false, count: count)
        for start in 0..<count where isMarked[start] && !wasVisited[start] {
            var spot = [start]
            var next = 0
            wasVisited[start] = true
            while next < spot.count {
                forEachNeighbour(spot[next]) {
                    if isMarked[$0], !wasVisited[$0] {
                        wasVisited[$0] = true
                        spot.append($0)
                    }
                }
                next += 1
            }
            if spot.count < Limits.smallestSpot {
                for square in spot { result[square] = false }
            }
        }
        return result
    }

    private static func forEachNeighbour(_ square: Int, action: (Int) -> Void) {
        let (row, column) = (square / columns, square % columns)
        for y in max(0, row - 1)...min(rows - 1, row + 1) {
            for x in max(0, column - 1)...min(columns - 1, column + 1) where y != row || x != column {
                action(y * columns + x)
            }
        }
    }
}
