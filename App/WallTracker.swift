import Foundation

/// Keeps a picture in place on a wall with the wall's own details, such as a
/// light switch, a poster or pencil marks.
///
/// ARKit does the main work. But on a nearly bare wall it has little to hold on
/// to, and a hand in front of the camera can pull it away. This remembers small
/// patches of the wall around the picture and checks whether they are still
/// where they belong. On a bare wall there is nothing to check, so it does
/// nothing.
///
/// PageTracker uses it too, for the print and the lines on a sheet of paper.
struct WallTracker {
    /// The last correction that the patches asked for, in metres.
    private(set) var lastShift: Float = 0
    /// How many patches agreed in the last look.
    private(set) var matchCount = 0
    /// How many of them look like nothing else around them. The squares on
    /// squared paper all look the same, so they can't tell where the paper is.
    private(set) var uniqueMatchCount = 0
    /// Whether the patches can tell how far the paper is turned. A drawn circle
    /// looks the same in every direction.
    private(set) var seesTurn = false
    /// How many patches are known to lie on the wall.
    var provenCount: Int { patches.filter(\.isProven).count }

    private enum Limits {
        /// How far around the board's middle patches are used, in metres.
        static let reach: Float = 0.35
        /// How far apart patches are. On paper they overlap, to have enough.
        static let paperSpacing: Float = 0.035
        static let patchSize: Float = 0.05
        static let mostPatches = 24
        static let mostPatchesOnPaper = 32
        /// How far a patch is looked for, in metres.
        static let search: Float = 0.042
        /// The smallest likeness that counts. 1 is exactly the same.
        static let likeness: Float = 0.8
        /// Patches agree when their shifts differ less than this, in metres.
        static let agreement: Float = 0.003
        static let fewestMatches = 3
        /// How exactly a patch shows its place, in metres, and the camera
        /// noise in one cell, in steps of brightness.
        static let patchError: Float = 0.0003
        static let cellNoise: Float = 3
        /// A turn counts if the patches show it this exactly, in radians.
        static let turnError: Double = 0.008
        /// Something in front of the wall seems to move when the phone does. A
        /// patch that stays put from two directions this far apart is on the wall.
        static let provingAngle: Float = 8 * .pi / 180
        /// A shift this large is a slip, which is repaired at once.
        static let slip: Float = 0.008
        static let looksBeforeRepair = 4
        /// A patch that was wrong this often is forgotten.
        static let mostFailures = 15
        /// The same for a proven patch. A hand may cover it for a while.
        static let mostProvenFailures = 200
        /// On paper, a hand covers patches for much longer.
        static let mostProvenFailuresOnPaper = 900
        /// Patches on paper only have to stay put for this many looks, because
        /// it's known where the paper is.
        static let looksToProveOnPaper = 15
        /// On paper, a shift up to this size is made at once if many patches
        /// agree. Beyond it, squared paper could look the same one square on.
        static let quickShift: Float = 0.0025
        static let matchesForQuickShift = 5
        /// A pattern that fits this well in a second place is a repeating one.
        static let repeatingLikeness: Float = 0.75
        /// Room for the unique patches, which count more.
        static let mostRepeating = 14
        static let patchesToCheck = 8
        /// How far all patches together are looked for on paper.
        static let paperSearch: Float = 0.015
        static let looksBeforeRepairOnPaper = 2
    }

    /// Half the width and height of the paper that the patches lie on. Nil on a wall.
    private let paper: SIMD2<Float>?

    init() { paper = nil }

    /// Only uses patches on a sheet of this size.
    init(paperWidth: Float, height: Float) {
        // The rim often curls up, so it's left out.
        paper = SIMD2(paperWidth, height) / 2 - 0.005
    }

    /// A small square of the wall, and how it looks.
    private struct Patch {
        static let cells = 20
        static let cellSize = Limits.patchSize / Float(cells)

        var column: Int
        var row: Int
        var middle: SIMD2<Float>
        /// Brightness minus the average, row by row from the lower left.
        var pattern: [Float]
        /// The pattern's typical strength.
        var strength: Float
        /// How quickly the pattern changes to the right and upwards.
        var slopes: [SIMD2<Float>]
        /// Turns differences in brightness into a shift.
        var solver: (a: Float, b: Float, c: Float)

        /// The directions it was seen from while it lay in the right place.
        var directions: [Vector] = []
        var isProven = false
        var isUnique = true
        var failures = 0
        var successes = 0
    }

    private struct Match {
        var middle: SIMD2<Float>
        var shift: SIMD2<Float>
        var patch: Int
    }

    /// What most patches say.
    private struct Agreement {
        var shift: Shift
        var count: Int
        var uniqueCount: Int
        var seesTurn = true
    }

    private var patches: [Patch] = []
    private var steadier = Steadier()
    private var slips: [Shift] = []
    private var lookNumber = 0
    /// The paper was moved, so the patches may be a few millimetres off.
    private var isUnsure = false

    /// Compares the wall with what it looked like.
    /// - Parameter camera: the camera's place relative to the board. The board
    ///   lies at the origin, with x to the right and y up.
    /// - Parameter learns: false while it isn't sure that the board is in its place.
    /// - Returns: how the board should move on the wall, if at all.
    mutating func look(image: GrayImage, camera: CameraView, learns: Bool = true) -> Shift? {
        lookNumber += 1
        matchCount = 0
        uniqueMatchCount = 0
        lastShift = 0

        var matches: [Match] = []
        var wall: Agreement?
        if paper == nil {
            matches = findPatches(near: .zero, image: image, camera: camera)
            wall = agreement(among: matches)
            if wall == nil, provenCount >= Limits.fewestMatches, lookNumber % 3 == 0 {
                matches = searchPatches(image: image, camera: camera)
                wall = agreement(among: matches)
            }
        } else {
            (matches, wall) = lookOnPaper(image: image, camera: camera)
        }

        let isInPlace = wall.map { $0.shift.size < 0.0015 } ?? (provenCount < Limits.fewestMatches)
        if isInPlace, learns {
            learnDirections(from: matches, image: image, camera: camera)
            if lookNumber % 5 == 1 {
                learnPatches(image: image, camera: camera)
            }
        }
        guard let wall else { return nil }

        matchCount = wall.count
        uniqueMatchCount = wall.uniqueCount
        seesTurn = wall.seesTurn
        lastShift = wall.shift.size
        return correction(for: wall.shift)
    }

    /// Squares alone can't tell a larger shift from one square less.
    private func isConvincing(_ wall: Agreement?) -> Bool {
        guard let wall else { return false }
        return wall.count >= Limits.matchesForQuickShift
            && (wall.uniqueCount > 1 || wall.shift.size < Limits.quickShift)
    }

    /// On paper, all patches together decide where it is, from time to time and
    /// whenever the last look wasn't sure.
    private mutating func lookOnPaper(image: GrayImage, camera: CameraView) -> ([Match], Agreement?) {
        // While a slip is being looked at, the patches are where they were found.
        var place = slips.last.map { SIMD2($0.right, $0.up) } ?? .zero
        if provenCount >= Limits.fewestMatches, lookNumber % (isUnsure ? 2 : 5) == 0,
           let found = searchTogether(image: image, camera: camera) {
            let distance = ((found - place) * (found - place)).sum().squareRoot()
            // Closer than half a square, the patches find it better themselves.
            if distance > Limits.quickShift { place = found }
        }
        let matches = findPatches(near: place, image: image, camera: camera)
        let wall = agreement(among: matches)
        isUnsure = !isConvincing(wall)
        return (matches, isUnsure ? nil : wall)
    }

    /// Tells that the paper was put somewhere else by other means.
    mutating func paperWasMoved() {
        isUnsure = true
        slips = []
        steadier = Steadier()
    }

    private mutating func correction(for shift: Shift) -> Shift? {
        if paper != nil, matchCount >= Limits.matchesForQuickShift,
           shift.size > Limits.quickShift / 2, shift.size < Limits.quickShift {
            slips = []
            steadier = Steadier()
            return shift
        }
        guard shift.size > (paper == nil ? Limits.slip : Limits.quickShift) else {
            slips = []
            return steadier.step(towards: shift)
        }
        if let last = slips.last, (last - shift).size > Limits.agreement {
            slips = []
        }
        slips.append(shift)
        guard slips.count >= (paper == nil ? Limits.looksBeforeRepair : Limits.looksBeforeRepairOnPaper)
        else { return nil }

        slips = []
        steadier = Steadier()
        return shift
    }

    // MARK: - Finding the patches again

    /// Looks for every patch close to where it should be.
    private func findPatches(
        near start: SIMD2<Float>,
        image: GrayImage,
        camera: CameraView
    ) -> [Match] {
        patches.indices.compactMap { index in
            refine(patches[index], from: start, image: image, camera: camera).map {
                Match(middle: patches[index].middle, shift: $0, patch: index)
            }
        }
    }

    /// Looks for the proven patches in a wider area. Slower.
    private func searchPatches(image: GrayImage, camera: CameraView) -> [Match] {
        let step = Patch.cellSize * 2
        let count = Int(Limits.search / step)
        var matches: [Match] = []

        for (index, patch) in patches.enumerated() where patch.isProven {
            var best: (likeness: Float, shift: SIMD2<Float>) = (0.6, .zero)
            for y in -count...count {
                for x in -count...count {
                    let shift = SIMD2(Float(x), Float(y)) * step
                    guard let seen = read(patch.middle + shift, image: image, camera: camera, every: 2),
                          let likeness = likeness(of: patch, to: seen, every: 2), likeness > best.likeness
                    else { continue }
                    best = (likeness, shift)
                }
            }
            guard best.likeness > 0.6,
                  let shift = refine(patch, from: best.shift, image: image, camera: camera)
            else { continue }
            matches.append(Match(middle: patch.middle, shift: shift, patch: index))
        }
        return matches
    }

    /// Looks for the one place where all proven patches together fit best. On
    /// squared paper, a single patch fits one square further on just as well.
    private func searchTogether(image: GrayImage, camera: CameraView) -> SIMD2<Float>? {
        let proven = patches.filter(\.isProven)
        let step = Patch.cellSize
        let count = Int(Limits.paperSearch / step)
        var best: (score: Float, place: SIMD2<Float>)?
        for y in -count...count {
            for x in -count...count {
                let place = SIMD2(Float(x), Float(y)) * step
                var score: Float = 0
                for patch in proven {
                    guard let seen = read(patch.middle + place, image: image, camera: camera, every: 2),
                          let likeness = likeness(of: patch, to: seen, every: 2)
                    else { continue }
                    score += max(0, likeness)
                }
                // Between equals, the nearest place is the most likely.
                score *= 1 - 0.1 * Float(x * x + y * y).squareRoot() / Float(count)
                if score > (best?.score ?? 0.4 * Float(Limits.fewestMatches)) {
                    best = (score, place)
                }
            }
        }
        return best?.place
    }

    /// Slides a patch until it looks most like the picture (Lucas-Kanade).
    private func refine(
        _ patch: Patch,
        from start: SIMD2<Float>,
        image: GrayImage,
        camera: CameraView
    ) -> SIMD2<Float>? {
        var shift = start
        for _ in 0..<6 {
            guard let seen = read(patch.middle + shift, image: image, camera: camera) else { return nil }
            let (average, strength) = Self.averageAndStrength(seen)
            guard strength > 0.3 * patch.strength else { return nil }

            let contrast = patch.strength / strength
            var sum = SIMD2<Float>.zero
            for i in seen.indices {
                let difference = (seen[i] - average) * contrast - patch.pattern[i]
                sum += patch.slopes[i] * max(-3 * patch.strength, min(3 * patch.strength, difference))
            }
            let step = SIMD2(
                patch.solver.a * sum.x + patch.solver.b * sum.y,
                patch.solver.b * sum.x + patch.solver.c * sum.y
            )
            shift -= step
            guard abs(shift.x - start.x) < 0.008, abs(shift.y - start.y) < 0.008 else { return nil }
            if (step * step).sum() < 1e-9 { break }
        }
        guard let seen = read(patch.middle + shift, image: image, camera: camera),
              let likeness = likeness(of: patch, to: seen, every: 1), likeness > Limits.likeness
        else { return nil }
        return shift
    }

    private func likeness(of patch: Patch, to seen: [Float], every step: Int) -> Float? {
        let (average, strength) = Self.averageAndStrength(seen)
        guard strength > 0.3 * patch.strength else { return nil }

        var sum: Float = 0
        var size: Float = 0
        var i = 0
        for row in stride(from: 0, to: Patch.cells, by: step) {
            for column in stride(from: 0, to: Patch.cells, by: step) {
                let value = patch.pattern[row * Patch.cells + column]
                sum += value * (seen[i] - average)
                size += value * value
                i += 1
            }
        }
        return sum / (size * strength * strength * Float(seen.count)).squareRoot()
    }

    /// What most proven patches have in common. Something in front of a patch
    /// gives another answer, and is outvoted.
    private func agreement(among matches: [Match]) -> Agreement? {
        let proven = matches.filter { patches[$0.patch].isProven }
        guard proven.count >= Limits.fewestMatches else { return nil }

        func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            let difference = a - b
            return (difference * difference).sum().squareRoot()
        }
        var agreeing: [Match] = []
        for candidate in proven {
            let others = proven.filter { distance($0.shift, candidate.shift) < Limits.agreement }
            if others.count > agreeing.count { agreeing = others }
        }
        guard agreeing.count >= Limits.fewestMatches, agreeing.count * 2 > proven.count else { return nil }

        let uniqueCount = agreeing.filter { patches[$0.patch].isUnique }.count
        if paper != nil {
            let (shift, seesTurn) = weighedShift(of: agreeing)
            return Agreement(shift: shift, count: agreeing.count, uniqueCount: uniqueCount, seesTurn: seesTurn)
        }
        let count = Float(agreeing.count)
        let shift = agreeing.map(\.shift).reduce(.zero, +) / count
        let middle = agreeing.map(\.middle).reduce(.zero, +) / count
        var turning: Float = 0
        var spread: Float = 0
        for match in agreeing {
            let arm = match.middle - middle
            let rest = match.shift - shift
            turning += arm.x * rest.y - arm.y * rest.x
            spread += (arm * arm).sum()
        }
        // Patches close together can't tell a turn from noise.
        let turn = (spread / count).squareRoot() > 0.08 ? turning / spread : 0
        // The board turns around its own middle, not around the patches'.
        return Agreement(
            shift: Shift(right: shift.x + turn * middle.y, up: shift.y - turn * middle.x, turn: turn),
            count: agreeing.count, uniqueCount: uniqueCount
        )
    }

    /// The slide and turn that fit the patches best. A patch with a line knows
    /// its place across the line much better than along it, so it only counts
    /// there. Otherwise a drawn circle would hide every turn.
    private func weighedShift(of matches: [Match]) -> (Shift, seesTurn: Bool) {
        // How certain every patch is in both directions.
        let certainties = matches.map { match -> [SIMD2<Float>] in
            let patch = patches[match.patch]
            let error = Limits.cellNoise * Limits.cellNoise + patch.strength * patch.strength / 4
            let floor = Limits.patchError * Limits.patchError
            let (a, b, c) = (patch.solver.a * error + floor, patch.solver.b * error, patch.solver.c * error + floor)
            let determinant = a * c - b * b
            return [SIMD2(c, -b) / determinant, SIMD2(-b, a) / determinant]
        }
        var trust = [Float](repeating: 1, count: matches.count)
        var best = Shift()
        var seesTurn = false

        // Patches that don't fit in with the others count less every time.
        for _ in 0..<4 {
            // Sums of the equations for right, up and turn.
            var matrix = [[Double]](repeating: [0, 0, 0], count: 3)
            var result = [Double](repeating: 0, count: 3)
            for (index, match) in matches.enumerated() {
                // A slide counts everywhere, a turn more the further out.
                let rows = [SIMD3(1, 0, -match.middle.y), SIMD3(0, 1, match.middle.x)]
                for i in 0..<2 {
                    for j in 0..<2 {
                        let weight = certainties[index][i][j] * trust[index]
                        for row in 0..<3 {
                            for column in 0..<3 {
                                matrix[row][column] += Double(rows[i][row] * weight * rows[j][column])
                            }
                            result[row] += Double(rows[i][row] * weight * match.shift[j])
                        }
                    }
                }
            }
            guard let all = PageSolver.solveEquations(matrix, result),
                  let turnDoubt = PageSolver.solveEquations(matrix, [0, 0, 1])?[2]
            else { return (best, false) }

            best = Shift(right: Float(all[0]), up: Float(all[1]), turn: Float(all[2]))
            var scatter: Float = 0
            for (index, match) in matches.enumerated() {
                let expected = SIMD2(
                    best.right - best.turn * match.middle.y, best.up + best.turn * match.middle.x
                )
                let rest = match.shift - expected
                let certainty = certainties[index]
                let distance = rest.x * (certainty[0] * rest).sum() + rest.y * (certainty[1] * rest).sum()
                scatter += trust[index] * distance
                trust[index] = 1 / (1 + distance / 4)
            }
            // The patches may scatter more than they should. Then the turn is
            // less certain, too.
            let excess = Double(max(1, scatter / Float(max(1, 2 * matches.count - 3))))
            seesTurn = turnDoubt * excess < Limits.turnError * Limits.turnError
            if !seesTurn, let slide = PageSolver.solveEquations(
                matrix.prefix(2).map { Array($0.prefix(2)) }, Array(result.prefix(2))
            ) {
                best = Shift(right: Float(slide[0]), up: Float(slide[1]))
            }
        }
        return (best, seesTurn)
    }

    // MARK: - Learning the wall

    /// Finds out which patches lie on the wall, and forgets the ones that don't.
    private mutating func learnDirections(from matches: [Match], image: GrayImage, camera: CameraView) {
        // From another direction, something in front of the wall is gone from its place.
        // A proven patch can change too, when somebody draws on it.
        for index in patches.indices where !matches.contains(where: { $0.patch == index }) {
            let patch = patches[index]
            let direction = normalized(camera.position - Vector(patch.middle.x, patch.middle.y, 0))
            let isSeenAnew = paper != nil || patch.directions.first.map { dot($0, direction) < cos(Limits.provingAngle) } ?? true
            if isSeenAnew, read(patch.middle, image: image, camera: camera, every: 10) != nil {
                patches[index].failures += 1
            }
        }
        for match in matches {
            let distance = (match.shift * match.shift).sum().squareRoot()
            let middle = Vector(match.middle.x, match.middle.y, 0)
            let direction = normalized(camera.position - middle)
            guard distance < Limits.agreement else {
                patches[match.patch].failures += 1
                continue
            }
            let seenFrom = patches[match.patch].directions
            let isNew = seenFrom.allSatisfy { dot($0, direction) < cos(Limits.provingAngle / 2) }
            if isNew, seenFrom.count < 12 {
                patches[match.patch].directions.append(direction)
            }
            patches[match.patch].failures = 0
            patches[match.patch].successes += 1
            if paper != nil, patches[match.patch].successes >= Limits.looksToProveOnPaper {
                patches[match.patch].isProven = true
            }
            if seenFrom.contains(where: { dot($0, direction) < cos(Limits.provingAngle) }) {
                patches[match.patch].isProven = true
            }
        }
        let mostProven = paper == nil ? Limits.mostProvenFailures : Limits.mostProvenFailuresOnPaper
        patches.removeAll { $0.failures > ($0.isProven ? mostProven : Limits.mostFailures) }
    }

    /// Remembers new patches where the wall has enough detail.
    private mutating func learnPatches(image: GrayImage, camera: CameraView) {
        let mostPatches = paper == nil ? Limits.mostPatches : Limits.mostPatchesOnPaper
        guard patches.count < mostPatches else { return }

        // From very far or very low, a patch is too blurry to remember.
        let isCloseEnough = camera.pixelsPerMetre(at: .zero) * Patch.cellSize > 1.5
        let isSteep = normalized(camera.position).z > 0.6
        guard isCloseEnough, isSteep else { return }

        // Patches have to lie on the paper with all their corners.
        let most = paper.map { (($0 - Limits.patchSize / 2) / Limits.paperSpacing).rounded(.toNearestOrAwayFromZero) }
            ?? SIMD2(repeating: Limits.reach / Limits.patchSize)
        guard most.min() >= 1 else { return }
        let (columns, rows) = (Int(most.x), Int(most.y))
        var found: [Patch] = []
        for row in -rows...rows {
            for column in -columns...columns
            where !patches.contains(where: { $0.row == row && $0.column == column }) {
                if let patch = makePatch(column: column, row: row, image: image, camera: camera) {
                    found.append(patch)
                }
            }
        }
        if paper == nil {
            // Close to the picture they are the most useful.
            found.sort { ($0.middle * $0.middle).sum() < ($1.middle * $1.middle).sum() }
        } else {
            found.sort { $0.strength > $1.strength }
            // Finding out takes time, so every look checks a few others.
            if found.count > Limits.patchesToCheck {
                let start = lookNumber / 5 * Limits.patchesToCheck % found.count
                found = Array((found[start...] + found[..<start]).prefix(Limits.patchesToCheck))
            }
            for i in found.indices {
                found[i].isUnique = isUnique(found[i], image: image, camera: camera)
            }
            let room = max(0, Limits.mostRepeating - patches.filter { !$0.isUnique }.count)
            found = found.filter(\.isUnique) + found.filter { !$0.isUnique }.prefix(room)
        }
        patches += found.prefix(min(6, mostPatches - patches.count))
    }

    /// False if the patch fits again a few millimetres further on, as the
    /// squares of squared paper do.
    private func isUnique(_ patch: Patch, image: GrayImage, camera: CameraView) -> Bool {
        let reach = 4
        let size = 2 * reach + 1
        var fits = [Float](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let place = patch.middle + SIMD2(Float(x - reach), Float(y - reach)) * Patch.cellSize
                guard let seen = read(place, image: image, camera: camera, every: 2) else { continue }
                fits[y * size + x] = likeness(of: patch, to: seen, every: 2) ?? 0
            }
        }
        // Around the right place the likeness falls off. If it rises again
        // somewhere else, the pattern repeats.
        for y in 1..<(size - 1) {
            for x in 1..<(size - 1) where max(abs(x - reach), abs(y - reach)) > 1 {
                let fit = fits[y * size + x]
                let around = [-1, 0, 1].flatMap { dy in [-1, 0, 1].map { fits[(y + dy) * size + x + $0] } }
                if fit > Limits.repeatingLikeness, fit >= around.max()! { return false }
            }
        }
        return true
    }

    private func makePatch(column: Int, row: Int, image: GrayImage, camera: CameraView) -> Patch? {
        var middle = SIMD2(Float(column), Float(row)) * Limits.patchSize
        if let paper {
            // Spread evenly up to the rim, where the print often is.
            let space = paper - Limits.patchSize / 2
            let count = (space / Limits.paperSpacing).rounded(.toNearestOrAwayFromZero)
            middle = SIMD2(Float(column), Float(row)) * space / count
        }
        let corners: [SIMD2<Float>] = [SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)]
        let isVisible = corners.allSatisfy { corner in
            let place = middle + corner * Limits.patchSize * 0.7
            guard let pixel = camera.pixel(of: Vector(place.x, place.y, 0)) else { return false }
            return image.brightness(at: pixel) != nil
        }
        guard isVisible, let seen = read(middle, image: image, camera: camera) else { return nil }

        let (average, strength) = Self.averageAndStrength(seen)
        guard strength > 3 else { return nil }

        let cells = Patch.cells
        var slopes = [SIMD2<Float>](repeating: .zero, count: seen.count)
        var (xx, xy, yy): (Float, Float, Float) = (0, 0, 0)
        for y in 1..<(cells - 1) {
            for x in 1..<(cells - 1) {
                let i = y * cells + x
                let slope = SIMD2(seen[i + 1] - seen[i - 1], seen[i + cells] - seen[i - cells]) / (2 * Patch.cellSize)
                slopes[i] = slope
                xx += slope.x * slope.x
                xy += slope.x * slope.y
                yy += slope.y * slope.y
            }
        }
        // A single straight line can slide along itself. A patch needs detail
        // in both directions.
        let half = (xx + yy) / 2
        let weakest = half - (((xx - yy) / 2) * ((xx - yy) / 2) + xy * xy).squareRoot()
        let weakestPerCell = (weakest / Float(seen.count)).squareRoot() * Patch.cellSize
        guard weakestPerCell > 0.8 else { return nil }

        let determinant = xx * yy - xy * xy
        return Patch(
            column: column, row: row, middle: middle,
            pattern: seen.map { $0 - average }, strength: strength, slopes: slopes,
            solver: (yy / determinant, -xy / determinant, xx / determinant)
        )
    }

    // MARK: - Reading the picture

    /// The brightness of all cells of a patch at `middle`. Nil if a part of it
    /// is outside the picture.
    private func read(
        _ middle: SIMD2<Float>,
        image: GrayImage,
        camera: CameraView,
        every step: Int = 1
    ) -> [Float]? {
        let size = Patch.cellSize
        let start = middle - Limits.patchSize / 2 + size / 2

        // Everything is flat, so three vectors are enough for all cells.
        func inCamera(_ direction: Vector) -> Vector {
            Vector(
                dot(direction, camera.right) * camera.focalLength.x,
                dot(direction, camera.down) * camera.focalLength.y,
                dot(direction, camera.forward)
            )
        }
        let origin = inCamera(Vector(start.x, start.y, 0) - camera.position)
        let toRight = inCamera(Vector(size, 0, 0))
        let toTop = inCamera(Vector(0, size, 0))

        var result: [Float] = []
        result.reserveCapacity((Patch.cells / step) * (Patch.cells / step))
        for row in stride(from: 0, to: Patch.cells, by: step) {
            for column in stride(from: 0, to: Patch.cells, by: step) {
                // Four places in every cell, against camera noise.
                var sum: Float = 0
                for (x, y) in [(-0.25, -0.25), (0.25, -0.25), (-0.25, 0.25), (0.25, 0.25)] as [(Float, Float)] {
                    let place = origin + toRight * (Float(column) + x) + toTop * (Float(row) + y)
                    guard place.z > 0.01,
                          let brightness = image.brightness(at: Pixel(place.x, place.y) / place.z + camera.opticalCenter)
                    else { return nil }
                    sum += brightness
                }
                result.append(sum / 4)
            }
        }
        return result
    }

    private static func averageAndStrength(_ values: [Float]) -> (average: Float, strength: Float) {
        let average = values.reduce(0, +) / Float(values.count)
        let sum = values.reduce(0) { $0 + ($1 - average) * ($1 - average) }
        return (average, (sum / Float(values.count)).squareRoot())
    }
}
