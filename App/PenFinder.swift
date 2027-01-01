import Foundation

/// A pen, seen from above: a straight bar that gets thin at its tip. Places are
/// on the page, measured from its middle in metres, to the right and up.
struct PenBar: Equatable {
    var tip: SIMD2<Float>
    var end: SIMD2<Float>
    var halfWidth: Float

    /// The part that gets thinner, and half the width of the tip itself.
    private static let taper: Float = 0.008
    private static let tipHalfWidth: Float = 0.0015

    var length: Float { distance(tip, end) }
    var direction: SIMD2<Float> { (end - tip) / max(0.001, length) }

    /// How far a place is from the pen's edge. Negative on the pen.
    func distance(to place: SIMD2<Float>) -> Float {
        let along = min(length, max(0, ((place - tip) * direction).sum()))
        let width = Self.tipHalfWidth + (halfWidth - Self.tipHalfWidth) * min(1, along / Self.taper)
        return distance(place, tip + direction * along) - width
    }

    private func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { ((a - b) * (a - b)).sum().squareRoot() }
}

/// Finds the pen in a hand.
///
/// ARKit hides the picture behind the hand by itself, with Apple's people
/// detection, but it leaves out the pen. So this looks for the pen alone:
/// something straight that touches the hand and that wasn't on the page before.
/// Without a hand it only learns how the page looks. A drawing, a ruler or a
/// shadow isn't a pen: they don't touch the hand, aren't straight, or have the
/// colour of the page.
struct PenFinder {
    static let columns = HandMask.columns
    static let rows = HandMask.rows
    private static let count = columns * rows

    /// The pen, if there is one.
    private(set) var pen: PenBar?
    /// How much each square belongs to the pen, from 0 to 1. The picture is hidden
    /// there. It comes from what the camera sees and not from the straight bar
    /// above, so it can't jump when the bar's ends are taken for each other.
    private(set) var cover = [Float](repeating: 0, count: count)
    /// The direction of the line through the pen when it was last clear.
    private var lineDirection: SIMD2<Float>?
    private var lineTime = -Double.infinity
    /// How fast the pen moves, in metres a second.
    private var coverSpeed = SIMD2<Float>.zero
    private var coverMiddle: (place: SIMD2<Float>, count: Float, time: Double)?
    /// The same before small holes are filled.
    private var seenCover = [Float](repeating: 0, count: count)
    /// Squares as dark as a black pen, without the red of a gap between fingers.
    private var isBlack = [Bool](repeating: false, count: count)
    /// Squares with the colour of the hand that Apple's detection left out.
    private var isFinger = [Bool](repeating: false, count: count)
    /// Apple's detection sometimes takes a whole sheet for a person. Then these
    /// are the squares where the hand and the pen really are. Nil when it's right.
    private(set) var correctedHand: [Bool]?
    /// Squares that could belong to a pen, for the developer view and tests.
    private(set) var isCandidate = [Bool](repeating: false, count: count)
    /// How clearly each of them is a pen, from 0 to 1. Apple's detection often
    /// takes a part of the pen for the hand, so squares in the hand count too.
    private(set) var clearness = [Float](repeating: 0, count: count)

    /// How each square looks without anything on it. Nil if it was never seen bare.
    private var known = [HandMask.Tone?](repeating: nil, count: count)
    /// Outside the hand: how a different square looked, and since when.
    private var waiting = [Float](repeating: -1, count: count)
    private var waitingSince = [Double](repeating: 0, count: count)
    private var light = HandMask.Tone(brightness: 1, blue: 0, red: 0)
    private var lastHand = -Double.infinity
    private var lastPen = -Double.infinity
    /// The hand's colour from the last time that Apple's detection was right.
    private var handTone: HandMask.Tone?
    /// How many looks in a row Apple's detection was wrong, and right.
    private var wrongLooks = 0
    private var rightLooks = 0
    /// How many looks in a row found a pen that points elsewhere.
    private var surprises = 0
    private var turns = 0
    /// How fast the pen's ends move, in metres a second.
    private var tipSpeed = SIMD2<Float>.zero
    private var endSpeed = SIMD2<Float>.zero

    private enum Limits {
        /// Smaller hands are noise, as a share of the page.
        static let smallestHand = 0.003
        /// Squares this close to Apple's hand aren't learned.
        static let rim = 6
        static let learningSpeed: Float = 0.15
        /// Colours closer than this are the same.
        static let sameColor: Float = 0.06
        /// A shadow leaves at least this share of the light.
        static let darkestShadow: Float = 0.42
        /// The same right under the hand.
        static let darkestUnderHand: Float = 0.2
        /// Skin is redder than the page, also in its own shadow.
        static let redOfSkin: Float = 0.05
        /// In the hand, a pen must differ this much from the skin.
        static let colorInHand: Float = 0.15
        /// Darker squares in the hand are gaps between the fingers.
        static let darkestInHand: Float = 0.2
        /// Darker than any shadow, as a share of the page's brightness.
        static let black: Float = 0.25
        /// A black pen stays black, but a dark gap between fingers glows red:
        /// the most redness, as a share of the way from the page to the skin.
        static let redOfBlack: Float = 0.4
        /// In bright light a black pen is dark grey, but then it has hardly any red.
        static let blackInLight: Float = 0.36
        static let redOfBlackInLight: Float = 0.3
        /// With this much colour, it's surely a pen.
        static let clearColor: Float = 0.3
        /// Seconds until something new that lies still belongs to the page. A
        /// resting pen should stay longer than that.
        static let stillTime = 6.0
        /// The same when there's no hand.
        static let stillTimeWithoutHand = 1.0
        /// The hand or the pen is sometimes missed for a few pictures.
        static let longestGap = 0.2

        /// This share of a hand can't look exactly like the bare page.
        static let mostPageInHand: Float = 0.45

        /// How far a tip without colour reaches, in millimetres.
        static let longestTip = 10
        /// How far a pen can stick out of the hand, in metres.
        static let longestPen: Float = 0.16
        /// The part of it that must be seen.
        static let shortestPen: Float = 0.016
        static let penWidths: ClosedRange<Float> = 0.005...0.020
        /// How far apart two parts of the same pen can be. Fingers lie between.
        static let longestHidden: Float = 0.045
    }

    mutating func update(page: Page, image: ColorImage, camera: CameraView, people applePeople: [Bool], time: Double) {
        var people = applePeople
        let tones = HandMask.readSquares(page: page, image: image, camera: camera)
        let handSize = people.lazy.filter { $0 }.count
        isCandidate = [Bool](repeating: false, count: Self.count)
        clearness = [Float](repeating: 0, count: Self.count)
        if time - lastPen > Limits.longestGap { pen = nil }
        if time - lastHand > Limits.longestGap {
            cover = [Float](repeating: 0, count: Self.count)
            seenCover = cover
            coverMiddle = nil
            coverSpeed = .zero
        }

        guard Double(handSize) > Limits.smallestHand * Double(Self.count) else {
            if time - lastHand > Limits.longestGap {
                pen = nil
                correctedHand = nil
                (wrongLooks, rightLooks) = (0, 0)
                learnWithoutHand(tones, time: time)
            }
            return
        }
        lastHand = time
        updateLight(tones, distance: Self.distances(to: people, most: Limits.rim + 1))
        var bare = known.indices.map { known[$0].map(withLight) }
        if looksLikePage(people, tones: tones, bare: bare) {
            // The light was judged without the sheet, so do that again.
            updateLight(tones, distance: nil)
            bare = known.indices.map { known[$0].map(withLight) }
            (wrongLooks, rightLooks) = (wrongLooks + 1, 0)
            people = (0..<Self.count).map { i in
                guard people[i], let tone = tones[i], let page = bare[i], let handTone else { return false }
                return Self.isSomethingElse(tone, on: page, hand: handTone) && Self.isSkin(tone, on: page, hand: handTone)
            }
            people = Self.withoutSpecks(people)
        } else {
            (wrongLooks, rightLooks) = (0, rightLooks + 1)
            if let tone = Self.typicalTone(tones, in: people) { handTone = tone }
        }
        let distance = Self.distances(to: people, most: 90)
        // What was under the hand from the start is only a guess.
        let everywhere = Self.filled(bare)
        let hand = handTone

        var isDifferent = [Bool](repeating: false, count: Self.count)
        for i in 0..<Self.count {
            guard let tone = tones[i], let page = everywhere[i] else { continue }
            // Print moves by a square when the page is found a little beside
            // its place, so the squares around count too.
            isDifferent[i] = Self.isSomethingElse(tone, on: page, hand: hand)
                && !Self.neighbours(of: i).contains { square in
                    everywhere[square].map { !Self.isSomethingElse(tone, on: $0, hand: hand) } ?? false
                }
        }
        let squareWidth = page.width / Float(Self.columns)
        let furthest = min(89, Int(Limits.longestPen / squareWidth))
        isBlack = [Bool](repeating: false, count: Self.count)
        isFinger = isBlack
        // A dark table or drawing can seem to move by a few squares.
        let darkestNear = Self.spread(Self.spread(Self.spread(everywhere.map { $0?.brightness ?? 0 }, min), min), min)
        for i in 0..<Self.count where distance[i] <= furthest {
            guard let tone = tones[i], let page = everywhere[i] else { continue }
            if let hand, darkestNear[i] > 60, tone.colorDistance(to: page) < 0.2,
               Self.isBlack(tone, on: page, hand: hand) {
                isBlack[i] = true
                isCandidate[i] = true
                clearness[i] = 1
                continue
            }
            guard isDifferent[i] else { continue }
            if let hand, Self.isSkin(tone, on: page, hand: hand) {
                isFinger[i] = !people[i] && Self.isClearSkin(tone, on: page, hand: hand)
                continue
            }
            let share = tone.brightness / max(8, page.brightness)
            if people[i] {
                // The gaps between fingers are dark, but have the skin's colour.
                guard let hand, share > Limits.darkestInHand else { continue }
                let away = tone.colorDistance(to: hand)
                guard away > Limits.colorInHand, tone.red < page.red + 0.5 * (hand.red - page.red) else { continue }
                clearness[i] = min(1, away / Limits.clearColor)
            } else {
                // The rim of a shadow is only a little different.
                let dark: Float = share < Limits.darkestShadow ? 0.7 : 0.15
                clearness[i] = min(1, max(dark, tone.colorDistance(to: page) / Limits.clearColor))
            }
            isCandidate[i] = true
        }
        if let found = findBar(people: people, tones: tones, page: everywhere, distance: distance, size: (page.width, page.height)) {
            follow(found, time: time)
        }
        updateCover(tones: tones, page: everywhere, people: people, distance: distance, size: (page.width, page.height), time: time)
        learnAround(tones, isDifferent: isDifferent, distance: distance, time: time)

        // Not at once, so that the mask doesn't flicker.
        if wrongLooks >= 2 || (correctedHand != nil && rightLooks < 6) {
            correctedHand = (0..<Self.count).map { people[$0] || isCandidate[$0] && distance[$0] < 12 }
        } else {
            correctedHand = nil
        }
    }

    /// Whether most of what should be a person looks exactly like the bare page.
    private func looksLikePage(_ people: [Bool], tones: [HandMask.Tone?], bare: [HandMask.Tone?]) -> Bool {
        var known: Float = 0, same: Float = 0, all: Float = 0
        for i in 0..<Self.count where people[i] {
            all += 1
            guard let tone = tones[i], let bare = bare[i] else { continue }
            known += 1
            if tone.colorDistance(to: bare) < 0.035, abs(tone.brightness / max(8, bare.brightness) - 1) < 0.25 { same += 1 }
        }
        return known > 0.5 * all && same > Limits.mostPageInHand * known
    }

    /// Marks everything that is connected to the hand and has another colour than
    /// the page. A shadow has the page's colour, only darker, so it doesn't count.
    /// Neither do white and grey parts of a pen, so those are looked for along
    /// the pen's line, where hardly any shadow falls.
    private mutating func updateCover(
        tones: [HandMask.Tone?], page: [HandMask.Tone?], people: [Bool], distance: [Int],
        size: (width: Float, height: Float), time: Double
    ) {
        var strength = [Float](repeating: 0, count: Self.count)
        for i in 0..<Self.count where isCandidate[i] {
            guard let tone = tones[i], let bare = page[i] else { continue }
            strength[i] = isBlack[i] ? 1 : min(1, max(0, (tone.colorDistance(to: bare) - 0.06) / 0.08))
        }
        let remembered = time - lineTime < 0.5 ? lineDirection : time == lastPen ? pen?.direction : nil
        let line = lineOfPen(strength, distance: distance, size: size, remembered: remembered)
        if let line, line.isSure { (lineDirection, lineTime) = (line.direction, time) }
        if let line {
            let across = SIMD2(-line.direction.y, line.direction.x)
            // Where the hand lies on the line, in millimetres along it.
            var handOnLine = [Bool](repeating: false, count: 400)
            for i in 0..<Self.count where people[i] || isFinger[i] {
                let place = Self.place(of: i, size: size) - line.middle
                let along = Int((place * line.direction).sum() * 1000) + 200
                if abs((place * across).sum()) < 0.003, along >= 1, along < 399 {
                    for near in along - 1...along + 1 { handOnLine[near] = true }
                }
            }
            // Where the pen is sure: its coloured parts and the hand.
            var isSure = handOnLine
            for i in 0..<Self.count where strength[i] > 0.7 {
                let place = Self.place(of: i, size: size) - line.middle
                let along = Int((place * line.direction).sum() * 1000) + 200
                if abs((place * across).sum()) < line.halfWidth, along >= 0, along < 400 { isSure[along] = true }
            }
            for i in 0..<Self.count where !people[i] && strength[i] < 1 && distance[i] < 60 {
                let place = Self.place(of: i, size: size) - line.middle
                let aside = abs((place * across).sum()), along = abs((place * line.direction).sum())
                // The direction isn't exact, so far away it can be a bit beside it.
                guard aside < line.halfWidth + 0.001 + 0.08 * along, along < Limits.longestPen * 0.7,
                      let tone = tones[i], let bare = page[i] else { continue }
                let share = tone.brightness / max(8, bare.brightness)
                if aside >= line.halfWidth + 0.001 {
                    // There, only bare metal counts: a shadow at a finger has some of the skin's red.
                    guard distance[i] < 14, abs(share - 1) > 0.15, tone.red < bare.red + 0.015 else { continue }
                }
                // A white pen on white paper can look just like the page. With
                // the hand on both sides, it's surely the pen.
                let millimetre = Int((place * line.direction).sum() * 1000) + 200
                let isBack = handOnLine[max(0, millimetre - 20)..<max(0, min(400, millimetre))].contains(true)
                    && handOnLine[min(400, max(0, millimetre))..<min(400, max(0, millimetre + 20))].contains(true)
                // Further out than a tip of metal reaches, a shadow can lie on the line.
                // It goes on beside the line, but a pen doesn't.
                if !isBack, !isSure[max(0, min(399, millimetre - Limits.longestTip))...max(0, min(399, millimetre + Limits.longestTip))].contains(true) {
                    let goesOnBeside = [Float(-1), 1].contains { side in
                        let beside = place + line.middle + across * side * (line.halfWidth + 0.004)
                        guard let next = Self.square(at: beside, size: size), !people[next],
                              let nextTone = tones[next], let nextBare = page[next] else { return false }
                        return abs(nextTone.brightness / max(8, nextBare.brightness) - share) < 0.07
                    }
                    if goesOnBeside { continue }
                }
                if isBack || abs(share - 1) > 0.07 || tone.colorDistance(to: bare) > 0.03 { strength[i] = max(strength[i], 0.9) }
            }
        }
        // Black alone could also be a dark drawing, so it must lie on the line.
        for i in 0..<Self.count where isBlack[i] {
            let isOnLine = line.map {
                abs(((Self.place(of: i, size: size) - $0.middle) * SIMD2(-$0.direction.y, $0.direction.x)).sum()) < $0.halfWidth + 0.002
            }
            if isOnLine != true { strength[i] = 0 }
        }
        // Fingers that Apple's detection missed. The pen's tip often touches only them.
        for i in 0..<Self.count where isFinger[i] { strength[i] = 1 }
        // A line that was just drawn also touches the pen, but it's thin.
        let thick = Self.spread(Self.spread(strength.indices.map { people[$0] ? 1 : strength[$0] }, min), max)
        let nearThick = Self.spread(thick, max)
        for i in 0..<Self.count { strength[i] = min(strength[i], nearThick[i]) }

        // Only what touches the hand, also across a small gap.
        var isConnected = [Bool](repeating: false, count: Self.count)
        var next = (0..<Self.count).filter { strength[$0] > 0.4 && distance[$0] <= 2 }
        for i in next { isConnected[i] = true }
        while let square = next.popLast() {
            let (row, column) = (square / Self.columns, square % Self.columns)
            for y in max(0, row - 2)...min(Self.rows - 1, row + 2) {
                for x in max(0, column - 2)...min(Self.columns - 1, column + 2) {
                    let i = y * Self.columns + x
                    if !isConnected[i], strength[i] > 0.4 { isConnected[i] = true; next.append(i) }
                }
            }
        }
        for i in 0..<Self.count {
            let new = isConnected[i] ? strength[i] : 0
            // It appears at once and fades away, so single wrong looks don't flicker.
            seenCover[i] = max(new, seenCover[i] * 0.35)
            if seenCover[i] < 0.05 { seenCover[i] = 0 }
        }
        cover = Self.closed(seenCover)
        followCover(isConnected, size: size, time: time)
    }

    private static func square(at place: SIMD2<Float>, size: (width: Float, height: Float)) -> Int? {
        let column = Int(((place.x / size.width + 0.5) * Float(columns)).rounded(.down))
        let row = Int(((0.5 - place.y / size.height) * Float(rows)).rounded(.down))
        return (0..<columns).contains(column) && (0..<rows).contains(row) ? row * columns + column : nil
    }

    private static func place(of square: Int, size: (width: Float, height: Float)) -> SIMD2<Float> {
        SIMD2(((Float(square % columns) + 0.5) / Float(columns) - 0.5) * size.width,
              (0.5 - (Float(square / columns) + 0.5) / Float(rows)) * size.height)
    }

    /// The line through the coloured parts of the pen. Its ends don't matter, so
    /// it's far steadier than the bar. Nil if they don't lie on a line.
    private func lineOfPen(
        _ strength: [Float], distance: [Int], size: (width: Float, height: Float), remembered: SIMD2<Float>?
    ) -> (middle: SIMD2<Float>, direction: SIMD2<Float>, halfWidth: Float, isSure: Bool)? {
        // Of a black pen only the black counts, not the shade in the palm behind it.
        let black = strength.indices.filter { isBlack[$0] && distance[$0] < 25 }
        if black.count > 40,
           let line = lineOfPen(through: black, distance: distance, size: size, remembered: nil) { return line }
        let strong = strength.indices.filter { strength[$0] > 0.7 && clearness[$0] > 0.5 && distance[$0] < 25 }
        return lineOfPen(through: strong, distance: distance, size: size, remembered: remembered)
    }

    private func lineOfPen(
        through strong: [Int], distance: [Int], size: (width: Float, height: Float), remembered: SIMD2<Float>?
    ) -> (middle: SIMD2<Float>, direction: SIMD2<Float>, halfWidth: Float, isSure: Bool)? {
        // The longest part gives the direction. Other dark or coloured things
        // near a hand, such as the table at the page's edge, would bend the line.
        var best: (score: Float, line: (middle: SIMD2<Float>, direction: SIMD2<Float>, halfWidth: Float))?
        for part in parts(of: strong, places: []) where part.count > 15 {
            let squares = part.map { strong[$0] }
            guard squares.contains(where: { distance[$0] <= 2 }) else { continue }
            guard let line = Self.line(through: squares.map { Self.place(of: $0, size: size) }) else { continue }
            let score = Float(squares.count) / max(1, line.halfWidth / 0.006)
            if score > best?.score ?? 0 { best = (score, line) }
        }
        guard var result = best?.line else {
            // Too little of it is seen, but a pen doesn't turn much in a moment.
            let largest = parts(of: strong, places: []).filter { part in part.contains { distance[strong[$0]] <= 2 } }
                .max { $0.count < $1.count }
            guard let remembered, let largest, largest.count > 8 else { return nil }
            let middle = largest.reduce(SIMD2<Float>.zero) { $0 + Self.place(of: strong[$1], size: size) } / Float(largest.count)
            return (middle, remembered, 0.005, false)
        }
        let all = strong.map { Self.place(of: $0, size: size) }
        for limit in [Float(0.008), 0.007] {
            let near = all.filter {
                let place = $0 - result.middle
                return abs((place * SIMD2(-result.direction.y, result.direction.x)).sum()) < limit
                    && abs((place * result.direction).sum()) < Limits.longestPen * 0.7
            }
            guard near.count > 20, let line = Self.line(through: near) else { return nil }
            result = line
        }
        return (result.middle, result.direction, min(Limits.penWidths.upperBound / 2, max(0.005, result.halfWidth)), true)
    }

    /// The line along something long. Nil if it isn't long.
    private static func line(
        through places: [SIMD2<Float>]
    ) -> (middle: SIMD2<Float>, direction: SIMD2<Float>, halfWidth: Float)? {
        let middle = places.reduce(SIMD2<Float>.zero, +) / Float(places.count)
        var xx: Float = 0, xy: Float = 0, yy: Float = 0
        for place in places {
            let d = place - middle
            xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y
        }
        let angle = 0.5 * atan2(2 * xy, xx - yy)
        let long = (xx + yy) / 2 + (((xx - yy) / 2) * ((xx - yy) / 2) + xy * xy).squareRoot()
        let wide = xx + yy - long
        guard long > 4 * wide else { return nil }
        // The squares of a bar are spread evenly over its width.
        return (middle, SIMD2(cos(angle), sin(angle)), (wide / Float(places.count)).squareRoot() * 1.732)
    }

    /// Works out how fast the pen moves, from the middle of what's seen of it.
    private mutating func followCover(_ isPen: [Bool], size: (width: Float, height: Float), time: Double) {
        var sum = SIMD2<Float>.zero, count: Float = 0
        for i in 0..<Self.count where isPen[i] {
            sum += SIMD2(Float(i % Self.columns), -Float(i / Self.columns))
            count += 1
        }
        guard count > 12 else {
            coverMiddle = nil
            coverSpeed = .zero
            return
        }
        let place = sum / count * SIMD2(size.width / Float(Self.columns), size.height / Float(Self.rows))
        // When a finger uncovers a part of it, the middle moves but the pen doesn't.
        if let last = coverMiddle, time - last.time < Limits.longestGap, time > last.time, abs(count / last.count - 1) < 0.2 {
            coverSpeed += ((place - last.place) / Float(time - last.time) - coverSpeed) * 0.4
        } else {
            coverSpeed *= 0.5
        }
        coverMiddle = (place, count, time)
    }

    /// How far the pen moves on in a moment, until the mask is on the screen.
    func coverShift(after delay: Float) -> SIMD2<Float> {
        let speed = (coverSpeed * coverSpeed).sum().squareRoot()
        // Slow movements are mostly noise.
        guard speed > 0.03 else { return .zero }
        return coverSpeed * (min(speed * delay, 0.008) / speed)
    }

    /// Gives each square the best value around it.
    private static func spread(_ values: [Float], _ better: (Float, Float) -> Float) -> [Float] {
        var result = values
        for i in values.indices {
            if i % columns > 0 { result[i] = better(result[i], values[i - 1]) }
            if i % columns < columns - 1 { result[i] = better(result[i], values[i + 1]) }
        }
        let old = result
        for i in values.indices {
            if i >= columns { result[i] = better(result[i], old[i - columns]) }
            if i < count - columns { result[i] = better(result[i], old[i + columns]) }
        }
        return result
    }

    /// Fills holes and notches of a few squares, such as glare on the pen.
    private static func closed(_ values: [Float]) -> [Float] {
        guard values.contains(where: { $0 > 0 }) else { return values }
        return spread(spread(spread(spread(values, max), max), min), min)
    }

    /// Where the pen will be a moment after the last look. Until the mask is on
    /// the screen, a quick pen has moved on.
    func pen(after delay: Float) -> PenBar? {
        guard var pen else { return nil }
        func ahead(_ speed: SIMD2<Float>) -> SIMD2<Float> {
            // Slow movements are mostly noise.
            let size = (speed * speed).sum().squareRoot()
            guard size > 0.03 else { return .zero }
            return speed * (min(size * delay, 0.008) / size)
        }
        pen.tip += ahead(tipSpeed)
        pen.end += ahead(endSpeed)
        return pen
    }

    // MARK: - The pen

    private mutating func follow(_ found: PenBar, time: Double) {
        var found = found
        guard let old = pen else {
            pen = found
            (tipSpeed, endSpeed, surprises, lastPen) = (.zero, .zero, 0, time)
            return
        }
        // A pen doesn't turn a lot from one picture to the next.
        guard abs((old.direction * found.direction).sum()) > 0.9 || surprises >= 3 else {
            surprises += 1
            return
        }
        surprises = 0
        // It can't be turned around at once either.
        turns = (old.direction * found.direction).sum() < 0 ? turns + 1 : 0
        if turns > 0 {
            if turns < 8 { (found.tip, found.end) = (found.end, found.tip) } else { turns = 0; pen = found; lastPen = time; return }
        }
        let new = Self.mixed(old, with: found)
        let passed = Float(max(0.015, time - lastPen))
        tipSpeed += ((new.tip - old.tip) / passed - tipSpeed) * 0.5
        endSpeed += ((new.end - old.end) / passed - endSpeed) * 0.5
        pen = new
        lastPen = time
    }

    /// Fingers in the shade, which Apple's detection often misses. Their colour
    /// differs from the page in the same way as the rest of the hand.
    private static func isSkin(_ tone: HandMask.Tone, on page: HandMask.Tone, hand: HandMask.Tone) -> Bool {
        let change = SIMD2(tone.red - page.red, tone.blue - page.blue)
        let skin = SIMD2(hand.red - page.red, hand.blue - page.blue)
        let size = (change * change).sum().squareRoot()
        let skinSize = (skin * skin).sum().squareRoot()
        guard skinSize > 0.05 else { return tone.colorDistance(to: hand) < 0.05 }
        // A shadow next to a hand is lit by the skin, so it has a little of its colour.
        if size <= 0.3 * skinSize {
            return tone.brightness < 0.85 * page.brightness && (change * skin).sum() > 0.85 * size * skinSize
        }
        // A red pen is far redder.
        return size < 2.2 * skinSize && (change * skin).sum() > 0.8 * size * skinSize
    }

    /// Black plastic isn't quite black in bright light. The gaps between fingers
    /// can be as dark, but the skin around makes them red.
    private static func isBlack(_ tone: HandMask.Tone, on page: HandMask.Tone, hand: HandMask.Tone) -> Bool {
        let share = tone.brightness / max(8, page.brightness)
        let redness = (tone.red - page.red) / max(0.05, hand.red - page.red)
        return share < Limits.black && redness < Limits.redOfBlack
            || share < Limits.blackInLight && redness < Limits.redOfBlackInLight
    }

    /// Surely a finger, and not a shadow that's lit by one.
    private static func isClearSkin(_ tone: HandMask.Tone, on page: HandMask.Tone, hand: HandMask.Tone) -> Bool {
        tone.colorDistance(to: page) > 0.6 * hand.colorDistance(to: page)
            && tone.brightness > 0.06 * page.brightness
    }

    /// Looks for the straight bar that explains the candidates best.
    private func findBar(
        people: [Bool], tones: [HandMask.Tone?], page: [HandMask.Tone?], distance: [Int], size: (width: Float, height: Float)
    ) -> PenBar? {
        let step = SIMD2(size.width / Float(Self.columns), size.height / Float(Self.rows))
        func place(_ square: Int) -> SIMD2<Float> {
            SIMD2((Float(square % Self.columns) + 0.5) * step.x - size.width / 2,
                  size.height / 2 - (Float(square / Self.columns) + 0.5) * step.y)
        }
        func square(at place: SIMD2<Float>) -> Int? {
            let column = Int(((place.x + size.width / 2) / step.x).rounded(.down))
            let row = Int(((size.height / 2 - place.y) / step.y).rounded(.down))
            guard column >= 0, row >= 0, column < Self.columns, row < Self.rows else { return nil }
            return row * Self.columns + column
        }
        /// What lies there. Nil is the page.
        func kind(at place: SIMD2<Float>) -> Kind? {
            guard let i = square(at: place) else { return .hidden }
            return clearness[i] > 0.1 ? .candidate : people[i] ? .hidden : nil
        }
        let squares = (0..<Self.count).filter { isCandidate[$0] }
        guard Float(squares.count) * step.x * step.y > Limits.shortestPen * Limits.penWidths.lowerBound else { return nil }
        let places = squares.map(place)
        let weights = squares.map { clearness[$0] }

        var best: (score: Float, bar: PenBar)?
        for degree in stride(from: Float(0), to: 180, by: 4) {
            if let found = bar(at: degree, places: places, weights: weights, area: step.x * step.y, kind: kind), found.score > best?.score ?? 0 { best = found }
        }
        guard let rough = best else { return nil }
        let roughAngle = atan2(rough.bar.direction.y, rough.bar.direction.x) * 180 / .pi
        for change in stride(from: Float(-3), through: 3, by: 1) {
            if let found = bar(at: roughAngle + change, places: places, weights: weights, area: step.x * step.y, kind: kind), found.score > best!.score { best = found }
        }
        guard var bar = best?.bar else { return nil }
        bar = joined(bar, places: places, squares: squares, isHand: { square(at: $0).map { people[$0] || clearness[$0] > 0.1 } ?? false })

        // It must be in the hand, not just beside it.
        let reach = stride(from: Float(-0.012), through: bar.length + 0.012, by: 0.003)
        guard reach.contains(where: { along in
            square(at: bar.tip + bar.direction * along).map { distance[$0] <= 2 } ?? false
        }) else { return nil }

        // A part of it can have the page's colour, such as a white pen on white
        // paper. It still shows a little: go on while it isn't quite the page.
        let across = SIMD2(-bar.direction.y, bar.direction.x)
        func goesOn(at end: SIMD2<Float>) -> Bool {
            var seen: Float = 0, other: Float = 0
            for side in stride(from: Float(-0.8), through: 0.8, by: 0.4) {
                guard let i = square(at: end + across * (side * bar.halfWidth)) else { continue }
                seen += 1
                if people[i], !isCandidate[i] {
                    // A finger can lie on it, but shows nothing of it.
                    seen -= 1
                } else if isCandidate[i] {
                    other += 1
                } else if let tone = tones[i], let bare = page[i],
                          abs(tone.brightness / max(8, bare.brightness) - 1) > 0.07 || tone.colorDistance(to: bare) > 0.03 {
                    other += 1
                }
            }
            return seen > 1 && other > 0.6 * seen
        }
        let longest = Limits.longestPen
        let direction = bar.direction
        func extended(_ end: SIMD2<Float>, _ direction: SIMD2<Float>) -> SIMD2<Float> {
            var last = end
            var length: Float = 0
            // A few places in between can look just like the page.
            while distanceBetween(last, end) + bar.length < longest, length < distanceBetween(last, end) + 0.012 {
                length += 0.003
                if goesOn(at: end + direction * length) { last = end + direction * length }
            }
            return last
        }
        /// How much of the bar's width is filled near one end, from 0 to 1.
        func fullness(of end: SIMD2<Float>, inwards: SIMD2<Float>) -> Float {
            var full: Float = 0
            for along in [Float(0), 0.002, 0.004] {
                for side in stride(from: Float(-1), through: 1, by: 0.25)
                where kind(at: end + inwards * along + across * (side * bar.halfWidth)) != nil { full += 1 }
            }
            return full / 27
        }
        func distanceBetween(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { ((a - b) * (a - b)).sum().squareRoot() }
        // The thinner end is the tip. It isn't made longer, because that would
        // hide the picture just where the person draws.
        // Somebody who writes also holds the pen so that the tip points away
        // from the hand, which counts when both ends look alike.
        let center = (bar.tip + bar.end) / 2
        var hand = SIMD2<Float>.zero, handCount: Float = 0
        for i in stride(from: 0, to: Self.count, by: 3) where people[i] {
            let place = place(i)
            if distanceBetween(place, center) < 0.07 { hand += place; handCount += 1 }
        }
        if handCount > 0 { hand /= handCount } else { hand = center }
        let pointsAway = (distanceBetween(bar.tip, hand) - distanceBetween(bar.end, hand)) / max(0.01, bar.length)
        if fullness(of: bar.tip, inwards: direction) - fullness(of: bar.end, inwards: -direction) > 0.8 * pointsAway {
            (bar.tip, bar.end) = (bar.end, bar.tip)
        }
        bar = widened(bar, places: places, squares: squares)
        bar.end = extended(bar.end, bar.direction)
        // The bar's sides are found from its whole length, so the tip can lie a
        // little beside the middle.
        let last = squares.indices.filter {
            let along = ((places[$0] - bar.tip) * bar.direction).sum()
            let aside = abs(((places[$0] - bar.tip) * across).sum())
            return along > -0.002 && along < 0.004 && aside < bar.halfWidth + 0.002
        }
        if last.count > 1 {
            let aside = last.reduce(Float(0)) { $0 + ((places[$1] - bar.tip) * across).sum() } / Float(last.count)
            bar.tip += across * aside
        }
        return bar
    }

    /// Fingers often hide the middle of a pen, and seen from the side its two
    /// parts don't lie on quite the same line. So this looks for the other part
    /// beyond the fingers and draws the pen through both.
    private func joined(
        _ bar: PenBar, places: [SIMD2<Float>], squares: [Int], isHand: (SIMD2<Float>) -> Bool
    ) -> PenBar {
        let across = SIMD2(-bar.direction.y, bar.direction.x)
        var best = bar
        var bestWeight: Float = 0
        for part in parts(of: squares, places: places) where part.count >= 8 {
            var middle = SIMD2<Float>.zero, weight: Float = 0
            for i in part { middle += places[i] * clearness[squares[i]]; weight += clearness[squares[i]] }
            middle /= weight
            let along = ((middle - bar.tip) * bar.direction).sum()
            // The nearer end of the bar, and the way from it to the other part.
            guard along < 0 || along > bar.length else { continue }
            let near = along < 0 ? bar.tip : bar.end
            let gap = along < 0 ? -along : along - bar.length
            let center = (bar.tip + bar.end) / 2
            let aside = abs(((middle - center) * across).sum())
            // The direction of a short part isn't certain.
            let bend: Float = bar.length < 0.045 ? 0.65 : 0.3
            guard gap < Limits.longestHidden, aside < bend * (gap + bar.length / 2), weight > bestWeight else { continue }

            // Only fingers may lie between them.
            let steps = stride(from: Float(0.1), through: 0.9, by: 0.1).map { isHand(near + (middle - near) * $0) }
            guard steps.filter({ $0 }).count >= 7 else { continue }

            let line = middle - center
            let direction = line / (line * line).sum().squareRoot()
            let side = SIMD2(-direction.y, direction.x)
            let reach = part.map { ((places[$0] - center) * direction).sum() }.sorted()
            var back: [Float] = []
            for i in places.indices where clearness[squares[i]] > 0.5 {
                let place = places[i] - center
                let along = (place * direction).sum()
                if abs((place * side).sum()) < bar.halfWidth, along < 0, along > -bar.length { back.append(along) }
            }
            back.sort()
            bestWeight = weight
            best = PenBar(
                tip: center + direction * reach[reach.count - 1 - reach.count / 50],
                end: center + direction * (back.isEmpty ? -bar.length / 2 : back[back.count / 50]),
                halfWidth: bar.halfWidth
            )
        }
        return best
    }

    /// Makes the back of the pen as wide as it really looks, and moves it to the
    /// middle of what's seen there. It's nearer to the camera than the tip.
    private func widened(_ bar: PenBar, places: [SIMD2<Float>], squares: [Int]) -> PenBar {
        let across = SIMD2(-bar.direction.y, bar.direction.x)
        var asides: [Float] = [], alongs: Float = 0
        for i in places.indices where clearness[squares[i]] > 0.5 {
            let place = places[i] - bar.tip
            let along = (place * bar.direction).sum(), aside = (place * across).sum()
            guard along > max(0.012, bar.length / 3), along < bar.length + 0.004, abs(aside) < bar.halfWidth + 0.005 else { continue }
            asides.append(aside)
            alongs += along
        }
        guard asides.count > 25 else { return bar }
        asides.sort()
        let low = asides[asides.count / 25], high = asides[asides.count - 1 - asides.count / 25]
        var result = bar
        // The tip stays where it is, so the rest turns around it.
        result.end += across * ((low + high) / 2 * bar.length / (alongs / Float(asides.count)))
        result.halfWidth = min(Limits.penWidths.upperBound, max(Limits.penWidths.lowerBound, high - low + 0.001)) / 2
        return result
    }

    /// Groups of clear squares that touch each other.
    private func parts(of squares: [Int], places: [SIMD2<Float>]) -> [[Int]] {
        var number = [Int: Int]()
        for (i, square) in squares.enumerated() where clearness[square] > 0.5 { number[square] = i }
        var result: [[Int]] = []
        for square in squares {
            guard let first = number.removeValue(forKey: square) else { continue }
            var part = [first]
            var next = 0
            while next < part.count {
                for neighbour in Self.neighbours(of: squares[part[next]]) {
                    if let i = number.removeValue(forKey: neighbour) { part.append(i) }
                }
                next += 1
            }
            result.append(part)
        }
        return result
    }

    private enum Kind { case candidate, hidden }

    /// The best bar in one direction, if there is any. The score is the area it
    /// explains, minus what lies right beside it.
    private func bar(at degree: Float, places: [SIMD2<Float>], weights: [Float], area: Float, kind: (SIMD2<Float>) -> Kind?) -> (score: Float, bar: PenBar)? {
        let angle = degree * .pi / 180
        let direction = SIMD2(cos(angle), sin(angle))
        let across = SIMD2(-direction.y, direction.x)
        let bin: Float = 0.001
        let offsets = places.map { ($0 * across).sum() }
        let lowest = offsets.min()! - 0.02
        var counts = [Float](repeating: 0, count: Int((offsets.max()! + 0.02 - lowest) / bin) + 1)
        for (offset, weight) in zip(offsets, weights) { counts[Int((offset - lowest) / bin)] += weight }
        var sums: [Float] = [0]
        for count in counts { sums.append(sums.last! + count) }

        var best: (score: Float, bar: PenBar)?
        for width in stride(from: 6, through: 18, by: 3) where counts.count > width + 8 {
            var top: (score: Float, left: Int) = (0, 0)
            for left in 4..<(counts.count - width - 4) {
                let inside = sums[left + width] - sums[left]
                let beside = sums[left] - sums[left - 4] + sums[left + width + 4] - sums[left + width]
                if inside - 0.6 * beside > top.score { top = (inside - 0.6 * beside, left) }
            }
            guard top.score > 0 else { continue }
            let from = lowest + Float(top.left) * bin
            let to = from + Float(width) * bin
            let found = segment(places, weights: weights, offsets: offsets, direction: direction, across: across, from: from, to: to, area: area, kind: kind)
            if let found, found.score > best?.score ?? 0 { best = found }
        }
        return best
    }

    /// The longest connected part between two parallel lines.
    private func segment(
        _ places: [SIMD2<Float>], weights: [Float], offsets: [Float], direction: SIMD2<Float>, across: SIMD2<Float>,
        from: Float, to: Float, area: Float, kind: (SIMD2<Float>) -> Kind?
    ) -> (score: Float, bar: PenBar)? {
        var inside: [(along: Float, offset: Float, weight: Float)] = []
        for i in places.indices where offsets[i] >= from && offsets[i] < to {
            inside.append(((places[i] * direction).sum(), offsets[i], weights[i]))
        }
        inside.sort { $0.along < $1.along }
        // Parts with a gap between them that a finger can explain belong together.
        var best = inside[0..<0]
        var start = 0
        for i in inside.indices.dropFirst() where inside[i].along - inside[i - 1].along > Limits.longestHidden {
            if i - start > best.count { best = inside[start..<i] }
            start = i
        }
        if inside.count - start > best.count { best = inside[start...] }
        // Less than half a square centimetre isn't enough to be sure.
        let sum = best.reduce(Float(0)) { $0 + $1.weight }
        guard sum * area > 0.00004 else { return nil }

        // A few squares at the ends are noise.
        let low = best[best.startIndex + best.count / 50].along
        let high = best[best.endIndex - 1 - best.count / 50].along
        let middle = best.reduce(Float(0)) { $0 + $1.offset * $1.weight } / sum
        let spread = (best.reduce(Float(0)) { $0 + ($1.offset - middle) * ($1.offset - middle) * $1.weight } / sum).squareRoot()
        // The squares of a bar are spread evenly over its width.
        let halfWidth = spread * 1.732
        guard high - low > Limits.shortestPen, Limits.penWidths.contains(2 * halfWidth),
              high - low > 2 * 2 * halfWidth
        else { return nil }

        // Count again beside this part only: a pen has free sides.
        var beside: Float = 0
        for i in places.indices {
            let away = abs(offsets[i] - middle)
            let along = (places[i] * direction).sum()
            if along > low, along < high, away > halfWidth + 0.0015, away < halfWidth + 0.0055 { beside += weights[i] }
        }
        // Between its ends there's only pen, or fingers in front of it.
        let line = across * middle
        var seen: Float = 0, page: Float = 0
        for along in stride(from: low, through: high, by: 0.002) {
            for side in stride(from: Float(-0.6), through: 0.6, by: 0.6) {
                switch kind(line + direction * along + across * (side * halfWidth)) {
                case .candidate: seen += 1
                case .hidden: break
                case nil: page += 1
                }
            }
        }
        let pageArea = page * 0.002 * 2 * halfWidth / 3
        let score = (sum - 0.6 * beside) * area - pageArea
        guard seen > 2 * page, score > 0.4 * sum * area else { return nil }
        return (score, PenBar(tip: line + direction * low, end: line + direction * high, halfWidth: halfWidth))
    }

    private static func largest(_ change: SIMD2<Float>) -> Float { max(abs(change.x), abs(change.y)) }

    /// Takes the shaking out of a pen that was seen before.
    private static func mixed(_ old: PenBar?, with new: PenBar) -> PenBar {
        guard let old else { return new }
        let moved = max(Self.largest(old.tip - new.tip), Self.largest(old.end - new.end))
        // A quick pen can't wait.
        let share = min(1, 0.35 + moved / 0.01)
        return PenBar(
            tip: old.tip + (new.tip - old.tip) * share,
            end: old.end + (new.end - old.end) * share,
            halfWidth: old.halfWidth + (new.halfWidth - old.halfWidth) * 0.2
        )
    }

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

    private static func neighbours(of square: Int) -> [Int] {
        let (row, column) = (square / columns, square % columns)
        var result: [Int] = []
        for y in max(0, row - 1)...min(rows - 1, row + 1) {
            for x in max(0, column - 1)...min(columns - 1, column + 1) { result.append(y * columns + x) }
        }
        return result
    }

    /// Keeps marked squares with enough others around them.
    private static func withoutSpecks(_ isMarked: [Bool]) -> [Bool] {
        isMarked.indices.map { i in isMarked[i] && neighbours(of: i).lazy.filter { isMarked[$0] }.count >= 5 }
    }
}
