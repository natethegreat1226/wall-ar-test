import Foundation

/// Where the paper isn't flat right now: a corner that is folded over, or an
/// edge that somebody lifts.
///
/// The page itself stays a flat rectangle. This follows the paper's real outline
/// from look to look and says how far each place of the picture has to move, on
/// the page's own plane, so that it still covers the same part of the paper as
/// seen from the camera.
struct PageBend: Equatable {
    /// A corner that is folded over. Corner 0 is the top left, then clockwise.
    struct Fold: Equatable {
        var corner: Int
        /// Where the fold meets the side that starts at the corner, and the one
        /// that ends there. In metres from the corner.
        var alongNext: Float
        var alongPrevious: Float
        /// Folded paper springs up a little, so its tip isn't exactly where the
        /// corner's mirror image would be.
        var tip = SIMD2<Float>.zero
    }

    static let places = EdgeFinder.placesPerSide

    /// For the 40 places on every side: how far outside the rectangle the
    /// paper's edge is, in metres. Negative is inside.
    private(set) var offsets = [[Float]](repeating: [Float](repeating: 0, count: places), count: 4)
    private(set) var folds: [Fold] = []

    /// Folds that were seen, but not often enough yet.
    private var foldLooks: [Int: (fold: Fold, count: Int)] = [:]
    /// How often a fold's corner was seen lying flat again.
    private var flatLooks: [Int: Int] = [:]

    init() {}

    /// A bend that is already known, for tests.
    init(offsets: [[Float]] = [], folds: [Fold] = []) {
        if offsets.count == 4 { self.offsets = offsets }
        self.folds = folds
        isLifted = offsets.count == 4
        isBent = isLifted
        drawnShare = isLifted ? 1 : 0
    }

    static func == (a: PageBend, b: PageBend) -> Bool { a.offsets == b.offsets && a.folds == b.folds && a.drawnShare == b.drawnShare }

    private enum Limits {
        /// How far the edge can go from one look to the next, in metres.
        static let reach: Float = 0.014
        /// An edge that rises more steeply than this isn't the same edge.
        static let steepest: Float = 0.7
        static let fewestPlaces = 12
        /// With fewer places than this, the edge is looked for further inside.
        static let placesToFollow = 28
        /// An edge that is this far off has left its place, if that many places agree.
        static let away: Float = 0.004
        static let placesAway = 10
        static let placesAtCorner = 4
        /// Smaller differences are curl and noise, and stay out of the picture.
        static let flat: Float = 0.004
        /// How far into the picture a bent edge reaches, at least and compared with
        /// how far it has moved.
        static let shallowest: Float = 0.03
        static let depth: Float = 5
        /// The picture only bends when a lift is seen this often in a row, and
        /// lies flat again after this many looks without one.
        static let looksToBend = 4
        static let looksToFlatten = 6
        static let most: Float = 0.09
        static let share: Float = 0.5
        static let looksForFold = 3
        /// Differences in brightness, from 0 to 255: at the edge of a fold, at the
        /// white back of the paper on white paper, and in the shadow of a fold.
        /// How much brighter or darker than the rest the table may be there.
        static let likeTable: Float = 0.18
        static let plainFold: Float = 0.85
        static let faintFold: Float = 0.65
        static let unbroken: Float = 0.94
        static let clearStep: Float = 10
        static let paleStep: Float = 4
        static let shadowStep: Float = 25
        static let looksToUnfold = 3
        static let smallestFold: Float = 0.03
        static let largestFold: Float = 0.13
    }

    /// The paper lies flat, as far as anybody can see.
    var isFlat: Bool { folds.isEmpty && !isLifted && drawnShare == 0 }

    /// How much of the bend shows in the picture, from 0 to 1.
    private(set) var drawnShare: Float = 0
    /// Whether the picture is bent. Unlike `isLifted`, it doesn't switch to and fro.
    private(set) var isBent = false
    /// How many looks in a row didn't agree with `isBent`.
    private var otherLooks = 0

    private mutating func settle() {
        otherLooks = isLifted == isBent ? 0 : otherLooks + 1
        if otherLooks >= (isBent ? Limits.looksToFlatten : Limits.looksToBend) {
            isBent.toggle()
            otherLooks = 0
        }
        drawnShare = isBent ? min(1, drawnShare + 0.2) : max(0, drawnShare - 0.2)
    }

    /// A corner looks folded, whether or not there's enough proof to crop it.
    private(set) var showsCrease = false

    /// Part of the outline has left its place, but the rest shows where the page is.
    private(set) var isLifted = false
    /// How the page itself has moved since the last look, going by the part of
    /// its outline that still forms a rectangle.
    private(set) var pageShift = Shift()
    /// Whether enough of the outline is in place to say where the page is.
    private(set) var isHeld = false

    /// Which places were seen in the last look.
    private var isSeen = [[Bool]](repeating: [Bool](repeating: false, count: places), count: 4)

    /// The position of a place on its side, from 0 to 1.
    static func position(of place: Int) -> Float { 0.04 + 0.92 * Float(place) / Float(places - 1) }

    // MARK: - Looking

    /// `hand` says for every square of HandMask whether a hand is there. The side
    /// of a hand on the paper looks just like an edge that is bent inwards.
    mutating func look(at page: Page, image: GrayImage, camera: CameraView, finder: EdgeFinder, hand: [Bool]? = nil, print: PrintMemory? = nil, isFaint: Bool = false) {
        let lengths = [page.width, page.height, page.width, page.height]
        let flatSides = finder.findSides(of: page, in: image, camera: camera, searchDistance: 0.006)
        guard flatSides.count == 4 else { return }
        findFolds(page, flatSides.map { withoutHand($0, lengths, hand) }, lengths, image, camera, print)
        // Marks on the table pass for faint edges that are lifted, but not for a fold.
        if isFaint {
            offsets = offsets.map { $0.map { _ in 0 } }
            isLifted = false
            isHeld = false
            pageShift = Shift()
            settle()
            return
        }

        var bent = finder.findSides(
            of: page, in: image, camera: camera, searchDistance: Limits.reach, outline: PageOutlineShape(offsets: offsets)
        )
        let corners = page.corners.compactMap(camera.pixel)
        guard bent.count == 4, corners.count == 4 else { return }
        // An edge that was lifted quickly is further inside the page by now.
        let lost = Set(bent.indices.filter { index in
            let side = bent[index], start = corners[index], end = corners[(index + 1) % 4]
            let near = side.steps.filter {
                abs(offset(of: $0.pixel, from: start, to: end, length: lengths[index]) - offsets[index][$0.place]) < 0.003
            }
            return Set(near.map(\.place)).count < Limits.placesToFollow
        })
        if !lost.isEmpty {
            // Or it was let go, and lies flat again.
            for index in lost { bent[index].steps += flatSides[index].steps }
            for further in [Float(0.025), 0.05] {
                let guess = PageOutlineShape(offsets: offsets.map { $0.map { max($0 - further, -Limits.most) } })
                let more = finder.findSides(
                    of: page, in: image, camera: camera, searchDistance: Limits.reach, outline: guess, only: lost
                )
                for index in lost where more.count == 4 { bent[index].steps += more[index].steps }
            }
        }
        isSeen = isSeen.map { $0.map { _ in false } }
        for side in bent {
            follow(
                side, from: corners[side.index], to: corners[(side.index + 1) % 4], length: lengths[side.index],
                depth: lengths[(side.index + 1) % 4], hand: hand
            )
        }
        separate(page)
        settle()
    }

    /// The page was put somewhere else, so what was known about its edges is over.
    /// A fold goes along with the paper, if it was only nudged.
    mutating func reset(keepsFolds: Bool = false) {
        let known = folds
        self = PageBend()
        if keepsFolds { folds = known }
    }

    /// Splits what the outline did into a movement of the whole sheet and the rest.
    private mutating func separate(_ page: Page) {
        struct Spot { var side: Int; var place: Int; var slopes: [Double]; var offset: Double }
        var spots: [Spot] = []
        for side in 0..<4 {
            for place in 0..<Self.places where isSeen[side][place] {
                let along = Self.position(of: place) - 0.5
                let slopes: [Float]
                switch side {
                case 0: slopes = [0, 1, along * page.width]
                case 1: slopes = [1, 0, along * page.height]
                case 2: slopes = [0, -1, along * page.width]
                default: slopes = [-1, 0, along * page.height]
                }
                spots.append(Spot(side: side, place: place, slopes: slopes.map(Double.init), offset: Double(offsets[side][place])))
            }
        }
        pageShift = Shift()
        let wasLifted = isLifted
        isLifted = false
        isHeld = false
        guard spots.count >= 40 else { return }

        // Least squares that ends up ignoring what is far from the rest.
        var move = [0.0, 0.0, 0.0]
        func rest(_ spot: Spot) -> Double { spot.offset - zip(spot.slopes, move).map(*).reduce(0, +) }
        for pass in 0..<8 {
            let scale = pass < 3 ? 0.004 : 0.0015
            var matrix = [[1.0, 0, 0], [0, 1.0, 0], [0, 0, 0.01]]
            var vector = [0.0, 0.0, 0.0]
            for spot in spots {
                let far = rest(spot) / scale
                let weight = 1 / ((1 + far * far) * (1 + far * far))
                for i in 0..<3 {
                    vector[i] += weight * spot.slopes[i] * spot.offset
                    for j in 0..<3 { matrix[i][j] += weight * spot.slopes[i] * spot.slopes[j] }
                }
            }
            guard let solved = PageSolver.solveEquations(matrix, vector) else { return }
            move = solved
        }
        let still = spots.filter { abs(rest($0)) < 0.002 }
        let away = spots.filter { abs(rest($0)) > (wasLifted ? 0.003 : 0.005) }
        let count = (0..<4).map { side in still.filter { $0.side == side }.count }
        // Two sides that meet in a corner say where the page is.
        let enough = wasLifted ? 12 : 22
        isHeld = (0..<4).contains { count[$0] >= enough && count[($0 + 1) % 4] >= enough }
        // If whole sides are off by the same everywhere, the sheet is flat, but
        // lies higher or lower than thought, such as on a pad.
        let isUneven = (0..<4).contains { side in
            guard away.filter({ $0.side == side }).count >= 8 else { return false }
            let rests = spots.filter { $0.side == side }.map(rest).sorted()
            return rests[rests.count * 9 / 10] - rests[rests.count / 10] > 0.004
        }
        isLifted = away.count >= 8 && isUneven && (isHeld || wasLifted)
        guard isLifted, isHeld else { return }
        pageShift = Shift(right: Float(move[0]), up: Float(move[1]), turn: Float(move[2]))
        // From now on the edges are measured from the page's new place.
        for side in 0..<4 {
            for place in 0..<Self.places {
                let along = Self.position(of: place) - 0.5
                let size = side % 2 == 0 ? page.width : page.height
                let straight = [Float(move[1]), Float(move[0]), -Float(move[1]), -Float(move[0])][side]
                offsets[side][place] -= straight + Float(move[2]) * along * size
            }
        }
    }

    /// The folded part of a side, as positions from 0 to 1.
    private func isFolded(_ side: Int, _ position: Float, _ length: Float) -> Bool {
        folds.contains {
            $0.corner == side && position * length < $0.alongNext
                || $0.corner == (side + 1) % 4 && (1 - position) * length < $0.alongPrevious
        }
    }

    /// How far outside a side of the page a pixel is, in metres.
    private func offset(of pixel: Pixel, from start: Pixel, to end: Pixel, length: Float) -> Float {
        let along = end - start
        let pixels = (along * along).sum().squareRoot()
        // Foreshortened a little differently along the side, which is less than the noise.
        return ((pixel - start) * Pixel(along.y, -along.x)).sum() / (pixels * pixels) * length // The corners go clockwise.
    }

    /// Finds the line along the side that goes on from the last look without a
    /// sudden step. Places where a hand is keep their distance to the next ones.
    private mutating func follow(
        _ side: EdgeFinder.Side, from start: Pixel, to end: Pixel, length: Float, depth: Float, hand: [Bool]?
    ) {
        let old = offsets[side.index]

        var seen = [[(offset: Float, drop: Float)]](repeating: [], count: Self.places)
        for step in side.steps where !isFolded(side.index, Self.position(of: step.place), length) {
            let offset = offset(of: step.pixel, from: start, to: end, length: length)
            if let hand, Self.isHand(hand, side.index, Self.position(of: step.place), min(0, offset) / depth) { continue }
            if abs(offset) < Limits.most { seen[step.place].append((offset, step.drop)) }
        }

        // The cheapest way from place to place, leaving out what doesn't fit.
        struct Stop { var place: Int; var offset: Float; var cost: Float; var before: Int }
        let spacing = 0.92 * length / Float(Self.places - 1)
        let missing: Float = 0.7
        var stops: [Stop] = []
        for place in seen.indices {
            let earlier = stops.count
            for (offset, drop) in seen[place] {
                // Lifted paper has a clear edge, because its own shadow is behind it.
                // An edge that is let go comes back at once, so flat costs little.
                let fromFlat = 0.1 + max(0, abs(offset) - Limits.away) / 0.04
                let own = min(0.4, abs(offset - old[place]) / 0.012, fromFlat)
                    + (abs(offset) < Limits.away ? 0 : 0.5 * max(0, 1 - drop / 50))
                var best = Stop(place: place, offset: offset, cost: own + missing * Float(place), before: -1)
                for i in 0..<earlier {
                    let gap = place - stops[i].place
                    let slope = abs(offset - stops[i].offset) / (Float(gap) * spacing)
                    guard slope < Limits.steepest else { continue }
                    let cost = stops[i].cost + own + slope * 0.4 + missing * Float(gap - 1)
                    if cost < best.cost { best.cost = cost; best.before = i }
                }
                stops.append(best)
            }
        }
        func total(_ stop: Stop) -> Float { stop.cost + missing * Float(Self.places - 1 - stop.place) }
        guard let last = stops.indices.min(by: { total(stops[$0]) < total(stops[$1]) }) else {
            forget(side.index, length)
            return
        }
        var found: [(place: Int, offset: Float)] = []
        var i = last
        while i >= 0 {
            found.append((stops[i].place, stops[i].offset))
            i = stops[i].before
        }
        found.reverse()
        found = withoutShortDetours(found)
        guard found.count >= Limits.fewestPlaces else {
            forget(side.index, length)
            return
        }
        for stop in found { isSeen[side.index][stop.place] = true }

        var new = old
        for place in 0..<Self.places {
            let next = found.first { $0.place >= place }
            let previous = found.last { $0.place <= place }
            var target: Float
            switch (previous, next) {
            case let (a?, b?):
                target = a.place == b.place ? a.offset
                    : a.offset + (b.offset - a.offset) * Float(place - a.place) / Float(b.place - a.place)
            case let (a?, nil): target = goingOn(from: a, to: place, found: Array(found.suffix(6)))
            case let (nil, b?): target = goingOn(from: b, to: place, found: Array(found.prefix(6)))
            default: continue
            }
            // Under a fold there is no edge, and nothing to bend.
            if isFolded(side.index, Self.position(of: place), length) { target = 0 }
            target = max(-Limits.most, min(Limits.most, target))
            new[place] = old[place] + (target - old[place]) * Limits.share
        }
        offsets[side.index] = new
    }

    /// Too little of a side can be seen, such as next to a large fold. What was
    /// known about it fades, unless the edge is up in the air right now.
    private mutating func forget(_ side: Int, _ length: Float) {
        for place in 0..<Self.places {
            if isFolded(side, Self.position(of: place), length) { offsets[side][place] *= 0.5 }
            else if !isLifted { offsets[side][place] *= 0.9 }
        }
    }

    /// Whether a hand is within 6 mm of a place next to a side of the page.
    /// `outside` is a share of the page, and negative inside it.
    private static func isHand(_ hand: [Bool], _ side: Int, _ position: Float, _ outside: Float) -> Bool {
        let x = [position, 1 + outside, 1 - position, -outside][side]
        let y = [-outside, position, 1 + outside, 1 - position][side]
        let column = Int(x * Float(HandMask.columns)), row = Int(y * Float(HandMask.rows))
        for dy in [-3, 0, 3] {
            for dx in [-3, 0, 3] {
                let c = max(0, min(HandMask.columns - 1, column + dx)), r = max(0, min(HandMask.rows - 1, row + dy))
                if hand[r * HandMask.columns + c] { return true }
            }
        }
        return false
    }

    /// Tape on a corner and marks on the table lead away from the edge, but only
    /// for a few places.
    private func withoutShortDetours(_ found: [(place: Int, offset: Float)]) -> [(place: Int, offset: Float)] {
        var result: [(place: Int, offset: Float)] = []
        var detour: [(place: Int, offset: Float)] = []
        // Paper is lifted at a corner. In the middle of a side, it's something on top.
        func ended(atCorner: Bool) -> [(place: Int, offset: Float)] {
            detour.count >= Limits.placesAway && (atCorner || result.count < Limits.placesAtCorner) ? detour : []
        }
        for stop in found {
            if abs(stop.offset) > Limits.away {
                detour.append(stop)
            } else {
                result += ended(atCorner: false) + [stop]
                detour = []
            }
        }
        return result + ended(atCorner: true)
    }

    /// Beyond the last place that can be seen, the edge goes on in its direction.
    private func goingOn(from known: (place: Int, offset: Float), to place: Int, found: [(place: Int, offset: Float)]) -> Float {
        guard abs(known.offset) > Limits.away, found.count >= 4, let first = found.first, let last = found.last, last.place > first.place else { return known.offset }
        let slope = (last.offset - first.offset) / Float(last.place - first.place)
        let distance = max(-12, min(12, place - known.place))
        return known.offset + slope * Float(distance)
    }

    // MARK: - Folded corners

    /// An arm across the page has edges, too.
    private func withoutHand(_ side: EdgeFinder.Side, _ lengths: [Float], _ hand: [Bool]?) -> EdgeFinder.Side {
        guard let hand else { return side }
        var result = side
        for place in 0..<Self.places where Self.isHand(hand, side.index, Self.position(of: place), 0) {
            result.isVisible[place] = false
        }
        return result
    }

    private mutating func findFolds(
        _ page: Page, _ sides: [EdgeFinder.Side], _ lengths: [Float], _ image: GrayImage, _ camera: CameraView,
        _ print: PrintMemory?
    ) {
        showsCrease = false
        for corner in 0..<4 {
            let next = sides[corner], previous = sides[(corner + 3) % 4]
            // How far from the corner each side begins to show.
            func start(_ side: EdgeFinder.Side, _ length: Float, isReversed: Bool) -> Float {
                let visible = (0..<Self.places).map { side.isVisible[isReversed ? Self.places - 1 - $0 : $0] == true }
                // Two of three in a row, because one alone can be anything.
                let first = visible.indices.dropLast(2).first { visible[$0] && (visible[$0 + 1] || visible[$0 + 2]) }
                return first.map { Self.position(of: $0) * length } ?? length
            }
            let a = start(next, lengths[corner], isReversed: false)
            let b = start(previous, lengths[(corner + 3) % 4], isReversed: true)

            if let known = folds.firstIndex(where: { $0.corner == corner }) {
                // The paper's edge shows again where it was folded away.
                func share(_ side: EdgeFinder.Side, _ length: Float, _ folded: Float, isReversed: Bool) -> Float {
                    let inside = (0..<Self.places).filter { Self.position(of: $0) * length < folded - 0.006 }
                    let shown = inside.filter { side.isVisible[isReversed ? Self.places - 1 - $0 : $0] == true }
                    return Float(shown.count) / Float(max(1, inside.count))
                }
                let shown = share(next, lengths[corner], folds[known].alongNext, isReversed: false)
                let other = share(previous, lengths[(corner + 3) % 4], folds[known].alongPrevious, isReversed: true)
                if shown + other > 1.1 {
                    flatLooks[corner, default: 0] += 1
                    if flatLooks[corner]! >= Limits.looksToUnfold {
                        folds.remove(at: known)
                        foldLooks[corner] = nil
                        flatLooks[corner] = nil
                        continue
                    }
                } else {
                    flatLooks[corner] = nil
                }
            }
            guard a > Limits.smallestFold, b > Limits.smallestFold,
                  a < Limits.largestFold, b < Limits.largestFold,
                  let fold = bestFold(page, corner, a, b, image, camera, print)
            else {
                foldLooks[corner] = nil
                continue
            }
            var count = 1
            if let earlier = foldLooks[corner], abs(earlier.fold.alongNext - fold.alongNext) < 0.008,
               abs(earlier.fold.alongPrevious - fold.alongPrevious) < 0.008 {
                count = earlier.count + 1
            }
            foldLooks[corner] = (fold, count)
            guard count >= Limits.looksForFold else { continue }
            if let known = folds.firstIndex(where: { $0.corner == corner }) {
                folds[known].alongNext += (fold.alongNext - folds[known].alongNext) * 0.3
                folds[known].alongPrevious += (fold.alongPrevious - folds[known].alongPrevious) * 0.3
                folds[known].tip += (fold.tip - folds[known].tip) * 0.3
            } else {
                folds.append(fold)
            }
        }
    }

    /// Tries folds that end near where the two sides stop, first roughly, then
    /// closely around the best ones. A fold shows a line between the two ends, and
    /// the two edges of the corner lying on the paper.
    private mutating func bestFold(
        _ page: Page, _ corner: Int, _ next: Float, _ previous: Float, _ image: GrayImage, _ camera: CameraView,
        _ print: PrintMemory?
    ) -> Fold? {
        typealias Try = (next: Float, previous: Float, score: Float)
        // A bright spot on the table can hide the last 2 cm of a side, so the fold
        // may be nearer to the corner than the side's first visible place.
        var rough: [Try] = []
        for i in -5...1 {
            for j in -5...1 {
                let a = next + Float(i) * 0.0045, b = previous + Float(j) * 0.0045
                let seen = edges(page, corner, a, b, image, camera, distance: 0.003)
                guard seen.line > 0.5, seen.flap > 0.3 else { continue }
                rough.append((a, b, 2 * seen.line + seen.flap))
            }
        }
        var best: Try?
        for start in rough.sorted(by: { $0.score > $1.score }).prefix(5) {
            for i in -2...2 {
                for j in -2...2 {
                    let a = start.next + Float(i) * 0.0015, b = start.previous + Float(j) * 0.0015
                    let seen = edges(page, corner, a, b, image, camera, distance: 0.0012)
                    guard seen.line > 0.6, seen.flap > 0.2 else { continue }
                    // The fold itself counts more than the edges behind it.
                    let score = (seen.line > Limits.plainFold ? 3 : 2) * seen.line + seen.flap
                    if score > best?.score ?? 0 { best = (a, b, score) }
                }
            }
        }
        guard let best else { return nil }
        let isOnTable = showsTable(page, corner, best.next, best.previous, image, camera)
        // Then where the tip lies: nearer to the fold, or to one side.
        var fold = Fold(corner: corner, alongNext: best.next, alongPrevious: best.previous)
        let shape = Self.shape(of: fold, width: page.width, height: page.height)
        let line = shape[3] - shape[1]
        let along = line / (line * line).sum().squareRoot()
        var back = SIMD2(along.y, -along.x)
        if ((shape[2] - shape[1]) * back).sum() > 0 { back = -back }
        let plainness = crease(page, shape[1], shape[3], image, camera, distance: 0.0012).share
        if plainness > Limits.plainFold { showsCrease = true }
        guard isOnTable || plainness > Limits.plainFold else { return nil }
        func findTip(_ step: Float) -> (tip: SIMD2<Float>, flap: Float, weaker: Float) {
            var best = (tip: SIMD2<Float>.zero, flap: Float(0), weaker: Float(0))
            for (move, range) in [(Float(0.004), 4), (0.0015, 2)] {
                let middle = best.tip
                best.flap = 0
                for i in -range...range {
                    for j in (range == 4 ? 0 : -range)...(range + 1) {
                        let tip = middle + along * (Float(i) * move) + back * (Float(j) * move)
                        let one = edge(page, shape[1], shape[2] + tip, image, camera, distance: move / 2, step: step)
                        let other = edge(page, shape[3], shape[2] + tip, image, camera, distance: move / 2, step: step)
                        // Without a clear difference, the mirror image is the better guess.
                        let score = (one + other) / 2 - (tip * tip).sum().squareRoot() * 4
                        if score > best.flap { best = (tip, score, min(one, other)) }
                    }
                }
            }
            return best
        }
        let clear = findTip(Limits.clearStep)
        fold.tip = clear.tip
        if isOnTable, clear.flap > 0.6, clear.weaker > 0.5 { return fold }
        // An unbroken line between the ends of both sides is hardly ever anything else.
        if isOnTable, plainness > Limits.unbroken, clear.flap > 0.4 { return fold }

        // The edges of a white back on white paper are faint, and in dim light so is
        // the fold. Then what was printed and drawn there has to be gone. Where the
        // table looks dark, that's the shadow of a raised corner, or it's tape. So
        // the fold has to be plain to see there.
        let leastLine = isOnTable ? Limits.faintFold : Limits.plainFold
        guard let print, plainness > leastLine else {
            return nil
        }
        fold.tip = findTip(Limits.paleStep).tip
        let hidden = Self.shape(of: fold, width: page.width, height: page.height)
        return print.isGone(in: hidden, page: page, image: image, camera: camera) ? fold : nil
    }

    /// Behind a folded corner the table shows. Tape on a corner also has straight
    /// edges, but it's darker or brighter than the table.
    private func showsTable(
        _ page: Page, _ corner: Int, _ next: Float, _ previous: Float, _ image: GrayImage, _ camera: CameraView
    ) -> Bool {
        let shape = Self.shape(
            of: Fold(corner: corner, alongNext: next, alongPrevious: previous), width: page.width, height: page.height
        )
        func light(_ spot: SIMD2<Float>) -> Float? { camera.pixel(of: page.point(spot)).flatMap(image.brightness) }
        func middle(_ values: [Float]) -> Float? { values.count < 4 ? nil : values.sorted()[values.count / 2] }
        // The part next to the corner is out of reach of the fold's shadow.
        var inside: [Float] = [], outside: [Float] = []
        for (a, b) in [(0.15, 0.15), (0.15, 0.4), (0.4, 0.15), (0.3, 0.3), (0.1, 0.6), (0.6, 0.1)] as [(Float, Float)] {
            if let value = light(shape[0] + (shape[1] - shape[0]) * a + (shape[3] - shape[0]) * b) { inside.append(value) }
        }
        let corners: [SIMD2<Float>] = [[-1, 1], [1, 1], [1, -1], [-1, -1]].map { $0 * [page.width / 2, page.height / 2] }
        for side in [corner, (corner + 3) % 4] {
            let from = corners[side], to = corners[(side + 1) % 4]
            let along = to - from
            let outward = SIMD2(-along.y, along.x) / (along * along).sum().squareRoot()
            // Tape sticks out over the page.
            let atCorner = side == corner ? next / 2 : (along * along).sum().squareRoot() - previous / 2
            if let value = light(from + along / (along * along).sum().squareRoot() * atCorner + outward * 0.006) { inside.append(value) }
            for share in [0.4, 0.5, 0.6] as [Float] {
                if let value = light(from + along * share + outward * 0.012) { outside.append(value) }
            }
        }
        guard let table = middle(outside), !inside.isEmpty else { return true }
        return inside.filter { abs($0 - table) < Limits.likeTable * table }.count * 4 >= inside.count * 3
    }

    /// How much of the fold's line and of the turned corner's two edges can be seen.
    private func edges(
        _ page: Page, _ corner: Int, _ next: Float, _ previous: Float,
        _ image: GrayImage, _ camera: CameraView, distance: Float
    ) -> (line: Float, flap: Float) {
        guard min(next, previous) > max(Limits.smallestFold, 0.3 * max(next, previous)) else { return (0, 0) }
        let fold = Fold(corner: corner, alongNext: next, alongPrevious: previous)
        let shape = Self.shape(of: fold, width: page.width, height: page.height)
        let (line, isShadow) = crease(page, shape[1], shape[3], image, camera, distance: distance)
        guard line > 0.5 else { return (line, 0) }
        let step = isShadow || line > Limits.plainFold ? Limits.paleStep : Limits.clearStep
        let one = edge(page, shape[1], shape[2], image, camera, distance: distance, step: step)
        let other = edge(page, shape[3], shape[2], image, camera, distance: distance, step: step)
        return (line, (one + other) / 2)
    }

    /// How much of a fold's line can be seen. If the paper's back is as bright as
    /// the table, there's no edge, but the raised fold still has a thin shadow.
    private func crease(
        _ page: Page, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ image: GrayImage, _ camera: CameraView, distance: Float
    ) -> (share: Float, isShadow: Bool) {
        let clear = edge(page, a, b, image, camera, distance: distance)
        guard clear < 0.9, let from = camera.pixel(of: page.point(a)), let to = camera.pixel(of: page.point(b)) else {
            return (clear, false)
        }
        let along = to - from, size = b - a
        let length = (along * along).sum().squareRoot()
        guard length > 12 else { return (clear, false) }
        let across = Pixel(along.y, -along.x) / length
        let reach = max(3, Int((length / max(1e-3, (size * size).sum().squareRoot()) * distance).rounded()))
        var dark = 0
        for i in 0..<24 {
            let middle = from + along * (0.08 + 0.84 * Float(i) / 23)
            func value(_ offset: Int) -> Float { image.brightness(at: middle + across * Float(offset)) ?? 0 }
            let darkest = (-reach...reach).map(value).min() ?? 0
            if min(value(reach + 6), value(-reach - 6)) - darkest > Limits.shadowStep { dark += 1 }
        }
        let shadow = Float(dark) / 24
        // A shadow has to be nearly complete, because drawings are full of lines.
        return shadow > 0.85 && shadow > clear ? (shadow, true) : (clear, false)
    }

    /// How much of a line on the page is an edge, compared at a distance in metres.
    private func edge(
        _ page: Page, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ image: GrayImage, _ camera: CameraView, distance: Float,
        step: Float = Limits.clearStep
    ) -> Float {
        guard let from = camera.pixel(of: page.point(a)), let to = camera.pixel(of: page.point(b)) else { return 0 }
        let along = to - from, size = b - a
        let pixels = ((along * along).sum() / max(1e-6, (size * size).sum())).squareRoot() * distance
        return Self.edgeShare(from: from, to: to, distance: pixels, step: step, image: image)
    }

    /// The share of a line where the brightness changes right there. Compares two
    /// strips next to the line, so that a thin drawn line doesn't count.
    private static func edgeShare(from: Pixel, to: Pixel, distance: Float, step: Float, image: GrayImage) -> Float {
        let along = to - from
        let length = (along * along).sum().squareRoot()
        guard length > 12 else { return 0 }
        let across = Pixel(along.y, -along.x) / length
        let count = 24
        let near = max(3, distance)
        var brighter = 0, darker = 0
        for i in 0..<count {
            let middle = from + along * (0.08 + 0.84 * Float(i) / Float(count - 1))
            func strip(_ direction: Float) -> Float? {
                var sum: Float = 0
                for extra in 0...2 {
                    let place = middle + across * (direction * (near + Float(extra)))
                    guard let value = image.brightness(at: place) else { return nil }
                    sum += value
                }
                return sum / 3
            }
            guard let one = strip(1), let other = strip(-1) else { return 0 }
            if one - other > step { brighter += 1 }
            if other - one > step { darker += 1 }
        }
        // An edge has its darker side on the same side everywhere.
        return Float(max(brighter, darker)) / Float(count)
    }

    // MARK: - The picture

    /// The four corners of what a fold hides: the page's corner, the two ends of
    /// the fold, and where the corner lies now. From the page's middle, in metres.
    static func shape(of fold: Fold, width: Float, height: Float) -> [SIMD2<Float>] {
        let corners: [SIMD2<Float>] = [[-1, 1], [1, 1], [1, -1], [-1, -1]].map { $0 * [width / 2, height / 2] }
        let corner = corners[fold.corner]
        func towards(_ other: SIMD2<Float>, _ distance: Float) -> SIMD2<Float> {
            let direction = other - corner
            return corner + direction / (direction * direction).sum().squareRoot() * distance
        }
        let a = towards(corners[(fold.corner + 1) % 4], fold.alongNext)
        let b = towards(corners[(fold.corner + 3) % 4], fold.alongPrevious)
        // The corner's mirror image on the other side of the fold.
        let line = b - a
        let foot = a + line * (((corner - a) * line).sum() / (line * line).sum())
        return [corner, a, foot * 2 - corner + fold.tip, b]
    }

    /// How far a place on the page has moved, both in metres from the middle.
    func shift(at spot: SIMD2<Float>, width: Float, height: Float) -> SIMD2<Float> {
        let u = max(0, min(1, spot.x / width + 0.5)), v = max(0, min(1, 0.5 - spot.y / height))
        func offset(_ side: Int, _ position: Float) -> Float {
            let place = (position - 0.04) / 0.92 * Float(Self.places - 1)
            // Between the first place and the corner, the edge goes on straight.
            let low = max(0, min(Self.places - 2, Int(place.rounded(.down))))
            let a = offsets[side][low], b = offsets[side][low + 1]
            let value = a + (b - a) * (place - Float(low))
            // What is as good as flat isn't bent at all, without a jump.
            let size = abs(value)
            return size <= Limits.flat ? 0 : size >= 2 * Limits.flat ? value : value * (size / Limits.flat - 1)
        }
        // A side only bends what is near it, so the rest of the picture stays as it
        // is. The further the edge has moved, the further in that reaches.
        func pull(_ side: Int, _ position: Float, _ distance: Float) -> Float {
            let value = offset(side, position)
            let depth = max(Limits.shallowest, abs(value) * Limits.depth)
            let share = max(0, 1 - distance / depth)
            return value * share * share * drawnShare
        }
        return SIMD2(
            pull(1, v, (1 - u) * width) - pull(3, 1 - v, u * width),
            pull(0, u, v * height) - pull(2, 1 - u, (1 - v) * height)
        )
    }
}

extension Page {
    /// A place in the room, from its distance to the page's middle.
    func point(_ spot: SIMD2<Float>) -> Vector { pose.center + pose.right * spot.x + pose.up * spot.y }
}

/// Tells a lifted edge from one that only looks like it. Someone has to hold up
/// paper, and nobody holds it perfectly still. If there's no hand, or nothing
/// changes, the page is measured as a flat one for a moment, which also puts
/// right what made the edge look lifted.
struct LiftWatch: Equatable {
    private enum Limits {
        static let timeAlone = 1.0
        static let timeUnchanged = 3.0
        /// Typical movement of the outline, in metres.
        static let unchanged: Float = 0.0015
        static let timeToMeasure = 1.5
    }

    private var start: (offsets: [Float], time: Double)?
    private var aloneSince: Double?
    private var measuringUntil = -Double.infinity

    static func == (a: LiftWatch, b: LiftWatch) -> Bool {
        a.start?.time == b.start?.time && a.aloneSince == b.aloneSince && a.measuringUntil == b.measuringUntil
    }

    func isMeasuring(at time: Double) -> Bool { time < measuringUntil }

    mutating func liesFlat() {
        start = nil
        aloneSince = nil
    }

    /// `isAlone` when hands are looked for, and there is none on the page.
    mutating func isDoubtful(_ offsets: [[Float]], time: Double, isAlone: Bool) -> Bool {
        let now: [Float] = Array(offsets.joined())
        let first = start ?? (now, time)
        var squares: Float = 0
        for (new, old) in zip(now, first.offsets) { squares += (new - old) * (new - old) }
        let change = (squares / Float(max(1, now.count))).squareRoot()
        start = change < Limits.unchanged ? first : (now, time)
        aloneSince = isAlone ? aloneSince ?? time : nil
        guard time - (start?.time ?? time) >= Limits.timeUnchanged || time - (aloneSince ?? time) >= Limits.timeAlone else {
            return false
        }
        liesFlat()
        measuringUntil = time + Limits.timeToMeasure
        return true
    }
}
