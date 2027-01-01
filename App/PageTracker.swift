import Foundation

/// Finds a sheet of paper, measures it, and keeps knowing where it is.
///
/// ARKit knows where the phone is, so a page that lies still needs no
/// tracking at all. This class adds what ARKit can't do:
/// - `start` turns four rough corners into an exact page.
/// - `follow` corrects small errors in every picture, also when a hand covers
///   part of the page, and notices when the paper is moved.
/// - Views from different directions are collected to measure the paper's true
///   size, without the person typing it in.
struct PageTracker {
    enum Status: String {
        case searching
        /// The page's edges are visible and it's in place.
        case following
        /// Too little of the page is visible. It stays where it was.
        case holding
    }

    private(set) var page: Page?
    private(set) var status = Status.searching
    /// The sides seen in the last picture, for the developer view.
    private(set) var sides: [EdgeFinder.Side] = []
    private(set) var mismatch: Float = 0
    /// The last correction, in metres.
    private(set) var lastShift: Float = 0
    private(set) var isMeasured = false

    /// The views from different directions, which measure the paper.
    private(set) var scan = PageScan()

    private var finder: EdgeFinder { fitter.finder }
    private let solver = PageSolver()
    private var fitter = PageFitter()
    /// The size is a standard one that fits what was seen first.
    private var hasStandardSize = false

    /// A new place for the page that has to be seen a few times first.
    private struct Proposal {
        var page: Page
        var firstSeen: Double
        var count: Int
    }
    /// From `follow`: the page was pushed a little.
    private var nearbyProposal: Proposal?
    /// From `check`: the page is somewhere else.
    private var farProposal: Proposal?
    /// From `correctSize`: the first guess of the size was wrong.
    private var sizeProposal: Proposal?

    /// From `correctHeight`: the paper lies higher or lower than thought.
    private var heightProposal: Proposal?
    /// What's printed and drawn on the page, and where that says the page is.
    private var printMemory = PrintMemory()
    private var printProposal: Proposal?
    /// The print said where the page is, and the edges haven't confirmed it yet.
    private var isRoughlyPlaced = false
    /// How many edge points the page shows as a rule.
    private var usualPoints: Float = 0
    /// Until then, the page may still be moving, going by its print.
    private var printMovingUntil = -Double.infinity
    private var lastPrintLook = -Double.infinity
    private var lastPrintLesson = -Double.infinity

    private var steadier = Steadier()
    /// How the paper is curled.
    private var outline = PageOutlineShape()
    private var lastLean = -Double.infinity
    /// Where the paper is folded or lifted. The page stays a flat rectangle.
    private(set) var bend = PageBend()
    private var lastHeld = -Double.infinity
    private var liftWatch = LiftWatch()
    private var lastTableLook = -Double.infinity
    private var lastLongerLook = -Double.infinity
    private var longerSheetSeen: Page?
    /// The plane that was measured. The paper can lie a little askew to it.
    private var measuredPlane: PicturePose?

    /// Print and lines on the paper. They keep the picture still while a hand
    /// or its shadow changes how the edges look. On blank paper there are none.
    private var marks: WallTracker?
    /// When the marks were last in place.
    private var marksSeen = -Double.infinity
    /// Where the paper was when the marks were seen, kept up to date with them.
    /// The edges may still move the page a little against its marks.
    private var marksPose = PicturePose(
        center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1)
    )

    /// The edges have clearly shown the paper since it was last moved. Before
    /// that it could be in the wrong place, and the marks would learn the table.
    private var isPlaceSure = false

    /// Places that the page has just left, to notice when it jumps to and fro.
    private var leftPlaces: [(page: Page, time: Double)] = []

    /// The step in brightness at the paper's edge when it was last seen clearly.
    private var contrast: Float?

    /// Until when a page that is being pushed is followed without waiting.
    private var movingUntil = -Double.infinity
    /// How fast the paper is being pushed, per second.
    private var speed = Shift()
    /// When a push was last seen, also a single time.
    private var pushSeen = -Double.infinity
    /// When the page was last seen clearly.
    private var lastSeen = -Double.infinity
    private var lastSearch = -Double.infinity
    /// Since when the edges clearly disagree with the marks.
    private var againstMarksSince: Double?
    /// Since when the edges haven't come to rest.
    private var restlessSince: Double?
    /// Searches since the page was last seen.
    private var searchesInVain = 0
    /// From `searchTable`: the page was found somewhere else.
    private var foundProposal: Proposal?
    /// Where the page was before it was found somewhere else, while nobody could
    /// see whether it was still there. If it is, the other one was another sheet.
    private var home: Page?
    private var lastHomeLook = -Double.infinity

    private enum Limits {
        /// Corrections below this are drift and applied smoothly. Larger ones
        /// mean that the paper was moved.
        static let smallShift: Float = 0.004
        /// Below this, in pixels, the page's height is right.
        static let mismatchAtRightHeight: Float = 1.2
        /// At the right height, the edges fit this much better than before.
        static let betterAtRightHeight: Float = 0.6
        static let mostHeightChange: Float = 0.03
        /// Seconds between two looks at how the paper lies, and the share of the
        /// difference that is corrected each time.
        static let leanInterval = 0.1
        /// The step in brightness at the edges that it takes.
        static let contrastForLean: Float = 15
        static let contrastForFold: Float = 5
        /// How often the print is asked whether the page is still there.
        static let printCheckInterval = 0.4
        /// If the page fits this much better without one side, that side is wrong.
        static let betterWithoutSide: Float = 0.5
        static let leanShare: Float = 0.03
        /// The paper really lies askew if the edges fit this much better then.
        static let betterWithLean: Float = 0.8
        static let mostLean: Float = 8 * .pi / 180
        static let mostLift: Float = 0.015
        /// Going back to a place that was left less than this long ago is
        /// jumping to and fro, if it's further away than `jump`.
        static let timeToGoBack = 20.0
        static let jump: Float = 0.02
        /// While this many marks are in place, the paper hasn't moved.
        static let marksToHold = 5
        static let uniqueMarksToHold = 2
        /// Seconds without marks after which unique ones are needed again.
        static let marksPause = 0.25
        static let marksInPlace: Float = 0.0025
        /// How much of a correction the edges may make then, in one look.
        static let edgesNextToMarks: Float = 0.2
        static let edgesNextToHand: Float = 0.004
        /// With this much between them for this many seconds, the marks are wrong.
        static let againstMarks: Float = 0.003
        static let timeAgainstMarks = 1.0
        /// Clear and faint edges are the same ones if they're this close.
        static let sameEdges: Float = 0.003
        /// Clear edges win if they're this much closer to the rough page than faint ones.
        static let closerToRough: Float = 0.6
        static let mismatchOfFaintSheet: Float = 1.5
        /// A sheet that sticks out this far was found at its full length.
        static let farFromRough: Float = 0.02
        static let longerInterval = 0.3
        static let tableInterval = 0.3
        static let wrongTable: Float = 0.04
        /// Seconds that a lifted page may stay where it is with too little to go by.
        static let timeWithoutHold = 0.8
        /// A corner that is this far off isn't just seen a little wrong.
        static let cornerMoved: Float = 0.015
        /// How far off the table's height can be, as ARKit knows it.
        static let heightError: Float = 0.01
        /// A size that is off by more than this was a wrong first fit.
        static let wrongSize: Float = 0.003
        static let mismatch: Float = 2.0
        /// Rough corners are good to a few percent of the size. A fit further
        /// off has stopped at something else.
        static let startSizeError: Float = 0.08
        /// Paper curls and its measured size is a little off, which shows most
        /// after it was moved. All sides together may be this far off.
        static let mismatchOfAllSides: Float = 4.0
        /// A shift this large that all sides agree on is a paper being pushed.
        static let push: Float = 0.007
        /// Seconds without a push until the page counts as lying still again.
        static let pushEnds = 0.3
        /// While it's being pushed, the page goes along with steps from this size,
        /// and is still moving at this many metres a second.
        static let stepOfPush: Float = 0.001
        static let slowestPush: Float = 0.03
        /// Seconds after a push in which a smaller one is enough to follow at once.
        static let pushAgain = 2.0
        static let nudge: Float = 0.05
        static let printInterval = 0.2
        /// Some print hardly tells how the page is turned, so clear edges may differ.
        static let edgesNextToPrint: Float = 0.015
        static let suddenLoss: Float = 0.7
        static let fewerThanUsual: Float = 0.85
        /// How far a pushed page may get between two looks at its print.
        static let printStep: Float = 0.025
        static let printLessonInterval = 2.0
        /// Seconds between two searches over the whole table.
        static let searchInterval = 0.09
        /// So many searches are quick. After them it's slower, to spare the battery.
        static let quickSearches = 20
        static let slowSearchInterval = 0.4
        /// A place on the table needs this many edge points, of 160.
        static let pointsToBelieve = 110
        static let pointsToSpare = 20
        /// With this many more points than the old place, one look is enough.
        static let pointsMorePlainly = 40
        static let pointsWhenPlainlyGone = 56
        static let pointsToBelieveNearby = 85
        /// With fewer than this, the page may not be where it was.
        static let pointsWhenGone = 80
        /// With fewer than this, a hand is there or the page is, partly by
        /// chance, on other lines. So the table is searched now and then.
        static let pointsWhenDoubtful = 130
        static let doubtfulSearchInterval = 0.5
        /// At least this much of the paper's edge must be in the picture, of 160.
        static let fewestPlacesInView = 70
        /// A place with this many points is believable, however many the old one has.
        static let nearlyAllPoints = 152
        /// Seconds that a place must be seen if it doesn't touch the old one.
        /// It could be another sheet, while an arm covers this one.
        static let timeBeforeJumping = 0.8
        /// The same while the old place can't be seen, because the phone looks
        /// somewhere else. Other sheets may lie there.
        static let timeBeforeJumpingUnseen = 3.0
        /// The old place can be seen if this many of its edge places are in the
        /// picture, of 160.
        static let placesToSeeIt = 80
        /// Seconds after which a place that was found is forgotten.
        static let timeToRemember = 5.0
        /// Seconds between two looks at the place where the page was before.
        static let homeInterval = 0.3
        /// Lines on squared paper can look like all four edges. Then the page
        /// keeps jumping by more than this, for longer than this.
        static let restlessShift: Float = 0.002
        static let timeUntilRestless = 0.3
        /// A new place must be seen this often and for this many seconds.
        static let looksBeforeMoving = 3
        static let timeBeforeMoving = 0.4
    }

    // MARK: - Finding the page

    /// Starts from a rough page. Returns false if its edges aren't really there.
    mutating func start(with rough: Page, image: GrayImage, camera: CameraView) -> Bool {
        let clear = PageFitter()
        var sensitive = clear
        sensitive.finder.isSensitive = true
        let byClearEdges = firstFit(to: rough, by: clear, image: image, camera: camera)
        let byFaintEdges = firstFit(to: rough, by: sensitive, image: image, camera: camera)

        // On a pale table, print can be clearer than the paper's edge. The clear
        // edges only count if the faint ones don't say anything else.
        var usesClearEdges = byFaintEdges == nil
        if let one = byClearEdges, let other = byFaintEdges {
            // Where they differ, the faint ones can also be the joints of light
            // tiles. Then the clear ones are much closer to the rough page.
            usesClearEdges = one.page.largestCornerDistance(to: other.page) < Limits.sameEdges
                || one.page.largestCornerDistance(to: rough) < Limits.closerToRough * other.page.largestCornerDistance(to: rough)
            // Edges that make a standard size are hardly a coincidence.
            if one.isStandard != other.isStandard { usesClearEdges = one.isStandard }
        }
        guard let found = usesClearEdges ? byClearEdges : byFaintEdges else { return false }

        self = PageTracker()
        fitter = usesClearEdges ? clear : sensitive
        page = found.page
        hasStandardSize = found.isStandard
        status = .following
        return true
    }

    /// ARKit's first guess of the table can be 10 cm too high or too low. The page
    /// then seems to have an odd size, and slides over the table whenever the phone
    /// moves. As soon as ARKit has measured the table under it, the page is laid
    /// there and fitted again. Returns true if that happened.
    mutating func lay(on table: PicturePose, image: GrayImage, camera: CameraView, time: Double) -> Bool {
        guard let page, !isMeasured, !hasStandardSize, time - lastTableLook >= Limits.tableInterval else { return false }
        lastTableLook = time
        // A pad or a book can be this high, so less doesn't say that it's wrong.
        guard abs(dot(page.pose.center - table.center, table.normal)) > Limits.wrongTable else { return false }
        var rough = page
        rough.pose = page.pose.laid(onto: table.center, normal: table.normal, seenFrom: camera.position)
        let scale = length(rough.pose.center - camera.position) / length(page.pose.center - camera.position)
        rough.width *= scale
        rough.height *= scale
        return start(with: rough, image: image, camera: camera)
    }

    private func firstFit(
        to rough: Page, by fitter: PageFitter, image: GrayImage, camera: CameraView
    ) -> (page: Page, isStandard: Bool)? {
        // Most sheets have a standard size. One that fits is a better guess than
        // a free size, which can stop at a line printed near the paper's edge.
        let sheets = fitter.standardSheets(near: rough, image: image, camera: camera)
        let standard = sheets
            .filter { $0.points >= Limits.pointsToBelieve && $0.showsAllSides && $0.mismatch < Limits.mismatch }
            .min { $0.mismatch < $1.mismatch } ?? sheets
            // White paper on other white paper shows only parts of its sides.
            // That's enough if the sheet lies on the table: a wrong size only
            // fits when it's a few centimetres too high or too low.
            .filter { sheet in
                sheet.sides.count == 4 && sheet.sides.allSatisfy(\.isGood)
                    && sheet.mismatch < Limits.mismatchOfFaintSheet
                    && abs(dot(sheet.page.pose.center - rough.pose.center, rough.pose.normal)) < Limits.heightError
            }
            .min { $0.mismatch < $1.mismatch }
            ?? longerSheet(than: rough, by: fitter, image: image, camera: camera)
        if let standard, standard.page.largestCornerDistance(to: rough) > Limits.farFromRough {
            return (standard.page, true)
        }
        guard let fitted = standard ?? fitter.sighting(
            of: rough, image: image, camera: camera, freedom: .placeAndSize
        ), abs(fitted.page.width / rough.width - 1) < Limits.startSizeError,
              abs(fitted.page.height / rough.height - 1) < Limits.startSizeError
        else { return nil }
        return (fitted.page, standard != nil)
    }

    /// Looks for the whole sheet again as long as the page has an unusual size,
    /// because the first picture may not have shown all of it.
    private mutating func findLongerSheet(image: GrayImage, camera: CameraView, time: Double) -> Bool {
        guard let page, time - lastLongerLook >= Limits.longerInterval else { return false }
        lastLongerLook = time
        guard let sheet = longerSheet(than: page, by: fitter, image: image, camera: camera) else {
            longerSheetSeen = nil
            return false
        }
        // One picture can be wrong, so it has to be the same sheet twice.
        guard let seen = longerSheetSeen, seen.largestCornerDistance(to: sheet.page) < Limits.farFromRough / 2 else {
            longerSheetSeen = sheet.page
            return false
        }
        longerSheetSeen = nil
        hasStandardSize = true
        move(to: sheet.page, time: time)
        lastSeen = time
        scan = PageScan()
        return true
    }

    /// A standard sheet of which only a part was found, because of tape on its
    /// corners or a printed line. All four sides of the whole sheet must show.
    private func longerSheet(
        than rough: Page, by fitter: PageFitter, image: GrayImage, camera: CameraView
    ) -> PageFitter.Sighting? {
        fitter.longerSheets(than: rough, image: image, camera: camera)
            .filter { sheet in
                sheet.showsAllSides && sheet.points >= Limits.pointsToBelieve
                    && sheet.mismatch < Limits.mismatchOfFaintSheet
                    && abs(dot(sheet.page.pose.center - rough.pose.center, rough.pose.normal)) < Limits.heightError
            }
            .max { $0.points < $1.points }
    }

    init() {}

    /// Continues with a page that is known already, in a replay.
    init(knownPage: Page, isSensitive: Bool = false) {
        fitter.finder.isSensitive = isSensitive
        page = knownPage
        page?.pose = knownPage.pose.straightened
        status = .following
        isMeasured = true
        scan = PageScan(viewsOfSize: 6)
    }

    /// Changes to coordinates in which the page is the origin.
    /// The app calls this once, when it ties the page to an ARKit anchor.
    mutating func makePageTheOrigin() {
        page?.pose = PicturePose(
            center: .zero,
            right: Vector(1, 0, 0),
            up: Vector(0, 1, 0),
            normal: Vector(0, 0, 1)
        )
        scan = PageScan()
        marks = nil
        steadier = Steadier()
        nearbyProposal = nil
        farProposal = nil
        sizeProposal = nil
        foundProposal = nil
        home = nil
        leftPlaces = []
        movingUntil = -.infinity
    }

    // MARK: - Finding a page that was moved

    /// The page isn't where it was, so somebody may have moved it. Moves the
    /// page and returns true if it can be seen clearly in another place.
    @discardableResult
    private mutating func searchTable(
        image: GrayImage, camera: CameraView, time: Double, isRestless: Bool = false
    ) -> Bool {
        let interval = foundProposal == nil && searchesInVain > Limits.quickSearches
            ? Limits.slowSearchInterval : Limits.searchInterval
        let isMoving = time < movingUntil
        // A push was just seen, so finding the paper further on is no surprise.
        let isPushed = isMoving || time - pushSeen < Limits.pushEnds
        guard let page, isPushed || time - lastSearch >= interval else { return false }
        lastSearch = time
        searchesInVain += 1

        // A new place has to show more than the old one. That's not needed
        // where the paper was expected to go.
        func isBelievable(_ sighting: PageFitter.Sighting, pointsMore: Int = 30) -> Bool {
            // Only the places inside the picture count, because the paper may have
            // been pushed partly out of it.
            let all = Float(EdgeFinder.placesPerSide * 4)
            let shareNow = Float(sides.filter { !$0.isThinLine }.map(\.points.count).reduce(0, +)) / Float(max(1, sides.map(\.placesInView).reduce(0, +)))
            let placesInView = sighting.sides.map(\.placesInView).reduce(0, +)
            let share = Float(sighting.points) / Float(max(1, placesInView))
            // A white page on a pale table never shows more than two thirds of its
            // edge. Next to the old place, about as much as usual is enough, if
            // it's plainly more than the old place shows.
            if pointsMore > 0, visiblePoints < Limits.pointsWhenGone, canSeePlace, isOverlapping(page, sighting.page),
               sighting.mismatch < Limits.mismatch, sighting.sides.allSatisfy(\.isGood),
               sighting.sides.contains(where: \.isClear),
               share >= max(Float(Limits.pointsToBelieveNearby), usualPoints * Limits.fewerThanUsual) / all,
               share >= shareNow + Float(pointsMore) / all,
               sighting.page.largestCornerDistance(to: page) > PageFitter.search / 2 { return true }
            return placesInView >= Limits.fewestPlacesInView
                && share >= Float(Limits.pointsToBelieve) / all
                && share >= min(Float(Limits.nearlyAllPoints) / all, shareNow + Float(pointsMore) / all)
                && sighting.sides.filter(\.isClearInView).count >= 3
                && sighting.mismatch < Limits.mismatchOfAllSides
                && sighting.page.largestCornerDistance(to: page) > PageFitter.search / 2
        }
        // In dim light, and with a hand on it, a paper shows only parts of its sides.
        // That's enough if it touches the old place, where next to nothing is left.
        // But it has to be seen there twice.
        func isFaintButLikely(_ sighting: PageFitter.Sighting) -> Bool {
            visiblePoints < Limits.pointsWhenPlainlyGone && canSeePlace
                && isOverlapping(page, sighting.page)
                && sighting.points >= Limits.pointsToBelieveNearby
                && sighting.sides.filter(\.isGood).count >= 3
                && sighting.sides.filter(\.isClear).count >= 2
                && sighting.mismatch < Limits.mismatch
                && sighting.page.largestCornerDistance(to: page) > PageFitter.search / 2
        }
        // A paper that is being pushed is nearby, and looking there is quick.
        if isMoving, let near = fitter.sighting(
            of: expected(page, at: time), image: image, camera: camera, freedom: .place
        ), isBelievable(near, pointsMore: 0) {
            push(to: near.page, time: time)
            return true
        }
        // Where lines look like edges, the old place shows as many points as the
        // right one, but they fit together less well.
        // With the paper's own contrast, faint paper is found next to darker things.
        // Without it, shadows help. So they take turns.
        guard var found = fitter.search(
            for: page, contrast: searchesInVain % 2 == 1 ? contrast : nil, image: image, camera: camera
        ) else { return false }
        found.page = found.page.upright(like: page.pose.up)
        let isSure = isBelievable(found) || isRestless && found.mismatch < mismatch / 2
            && isBelievable(found, pointsMore: -Limits.pointsToSpare)
        guard isSure || isFaintButLikely(found), !isJumpingBack(to: found.page, time: time) else { return false } // One bad picture doesn't undo what was seen before.

        // A page that is still being pushed is a bit further on in every look.
        let earlier: Proposal
        if let proposal = foundProposal, time - proposal.firstSeen < Limits.timeToRemember,
           proposal.page.largestCornerDistance(to: found.page) < 0.08 {
            earlier = proposal
            foundProposal?.page = found.page
        } else {
            earlier = Proposal(page: found.page, firstSeen: time, count: 1)
            foundProposal = earlier
            // The paper is next to its old place, where hardly any edge is left.
            let isPlain = visiblePoints < Limits.pointsWhenGone && canSeePlace && isOverlapping(page, found.page)
                && found.mismatch < Limits.mismatch && found.points >= visiblePoints + Limits.pointsMorePlainly
            guard isPushed || isPlain, isSure else { return false }
        }

        if let wait = timeBeforeJumping(to: found.page, time: time), time - earlier.firstSeen >= wait {
            rememberHome(page, leavingFor: found.page)
            push(to: found.page, time: time)
            return true
        }
        return false
    }

    /// How long the page must be seen in another place before it counts as moved
    /// there. Nil if it's still in its old place, so the other one is another sheet.
    private func timeBeforeJumping(to new: Page, time: Double) -> Double? {
        // Two sheets can't lie on top of each other, so this must be ours.
        guard let page, !isOverlapping(page, new) else { return 0 }
        if sides.contains(where: \.isClear) || time - marksSeen < Limits.timeBeforeJumping { return nil }
        return canSeePlace ? Limits.timeBeforeJumping : Limits.timeBeforeJumpingUnseen
    }

    private func isOverlapping(_ page: Page, _ other: Page) -> Bool {
        length(page.pose.center - other.pose.center) < min(page.width, page.height) * 0.8
    }

    /// Whether the place where the page should be is in the picture.
    private var canSeePlace: Bool {
        sides.map(\.placesInView).reduce(0, +) >= Limits.placesToSeeIt
    }

    private mutating func rememberHome(_ old: Page, leavingFor new: Page) {
        guard !isOverlapping(old, new) else { return }
        home = canSeePlace ? nil : old
    }

    /// Goes back if the page still lies where it was before. Returns true then.
    private mutating func returnHome(image: GrayImage, camera: CameraView, time: Double) -> Bool {
        guard let home, time - lastHomeLook >= Limits.homeInterval else { return false }
        lastHomeLook = time
        let seen = finder.findSides(of: home, in: image, camera: camera, searchDistance: PageFitter.search)
        guard seen.map(\.placesInView).reduce(0, +) >= Limits.pointsToBelieve else { return false }
        self.home = nil // It's plain to see now, so one look is enough.
        guard let sighting = fitter.sighting(of: home, image: image, camera: camera, freedom: .place),
              sighting.sides.filter(\.isClearInView).count >= 3,
              sighting.mismatch < Limits.mismatchOfAllSides
        else { return false }
        move(to: sighting.page, time: time)
        lastSeen = time
        status = .following
        return true
    }

    /// How fast the page moves right now, per second. Zero while it lies still.
    var currentSpeed: Shift { lastSeen < movingUntil && status == .following ? speed : Shift() }

    /// Goes along with a paper that is being pushed, and notes how fast it is.
    private mutating func push(to new: Page, time: Double) {
        let passed = time - lastSeen
        if let page, passed > 0, passed < Limits.pushEnds {
            speed = Shift(from: page.pose, to: new.pose) / Float(passed)
        } else {
            speed = Shift()
        }
        move(to: new, time: time)
        lastSeen = time
        movingUntil = time + Limits.pushEnds
        status = .following
    }

    /// Where a page that is being pushed should be by now.
    private func expected(_ page: Page, at time: Double) -> Page {
        guard time < movingUntil else { return page }
        var result = page
        result.pose = (speed * Float(time - lastSeen)).applied(to: page.pose)
        return result
    }

    private mutating func move(to newPage: Page, time: Double) {
        isPlaceSure = false
        carry(to: newPage, time: time)
        steadier = Steadier()
        nearbyProposal = nil
        farProposal = nil
        sizeProposal = nil
        heightProposal = nil
        foundProposal = nil
        restlessSince = nil
    }

    /// Puts the page somewhere else, with everything that's known about it.
    private mutating func carry(to newPage: Page, time: Double) {
        if let page {
            if page.largestCornerDistance(to: newPage) > Limits.jump { leftPlaces.append((page, time)) }
            let distance = page.largestCornerDistance(to: newPage)
            if distance > Limits.smallShift { bend.reset(keepsFolds: distance < Limits.nudge) }
            scan.pageMoved(from: page.pose, to: newPage.pose)
            if page.width == newPage.width, page.height == newPage.height {
                marksPose = marksPose.carried(from: page.pose, to: newPage.pose)
                marks?.paperWasMoved()
                marksSeen = -.infinity
            } else {
                marks = nil
            }
        }
        page = newPage
    }

    // MARK: - Following the page

    /// Follows the marks on the paper. Returns true if they are all in place, so
    /// the paper can't have moved.
    private mutating func followMarks(image: GrayImage, camera: CameraView, time: Double) -> Bool {
        guard let page, isMeasured else { return false }
        if marks == nil {
            marks = WallTracker(paperWidth: page.width, height: page.height)
            marksPose = page.pose
        }
        let flat = PicturePose(
            center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1)
        )
        if let step = marks?.look(image: image, camera: camera.carried(from: marksPose, to: flat), learns: isPlaceSure) {
            let newPose = step.applied(to: marksPose)
            let pose = page.pose.carried(from: marksPose, to: newPose)
            scan.pageMoved(from: page.pose, to: pose)
            self.page?.pose = pose
            marksPose = newPose
        }
        guard let marks, marks.matchCount >= Limits.marksToHold, marks.lastShift < Limits.marksInPlace
        else { return false }
        // Squared paper looks the same one square further on. So it takes unique
        // marks to begin with, but not as long as nothing has moved since.
        guard marks.uniqueMatchCount >= Limits.uniqueMarksToHold || time - marksSeen < Limits.marksPause
        else { return false }
        marksSeen = time
        return true
    }

    /// Compares the page with a new picture and corrects it. `time` is in seconds.
    /// While it's touched, the edges are less reliable than the marks.
    mutating func follow(image: GrayImage, camera: CameraView, time: Double, isTouched: Bool = false, hand: [Bool]? = nil) {
        defer { learnPrint(image: image, camera: camera, time: time, hand: hand) }
        if returnHome(image: image, camera: camera, time: time) { return }
        if followBend(image: image, camera: camera, time: time, hand: hand, isTouched: isTouched) { return }
        let isHeldByMarks = followMarks(image: image, camera: camera, time: time)
        guard let page else { return }

        // A pushed paper goes on moving, or it has stopped. Lines on the table can
        // look like edges in one of the two places, so the clearer one counts.
        var start = page
        if isMeasured { outline.adapt(to: page, camera: camera) }
        let shape = isMeasured ? outline : nil
        sides = finder.findSides(of: page, in: image, camera: camera, searchDistance: PageFitter.search, outline: shape)
        if time < movingUntil {
            let guess = expected(page, at: time)
            let ahead = finder.findSides(of: guess, in: image, camera: camera, searchDistance: PageFitter.search, outline: shape)
            if ahead.map(\.points.count).reduce(0, +) >= visiblePoints {
                start = guess
                sides = ahead
            }
        }
        if sides.filter(\.isClearInView).count >= 3, visiblePoints >= Limits.pointsWhenGone, lastShift < Limits.smallShift {
            isPlaceSure = true
            contrast = sides.map(\.step).sorted()[1]
        }
        if Float(visiblePoints) > Limits.suddenLoss * usualPoints {
            usualPoints += (Float(visiblePoints) - usualPoints) * 0.1
        }
        let view = PageSolver.View(camera: camera, sides: sides)

        if !isMeasured, !hasStandardSize {
            if findLongerSheet(image: image, camera: camera, time: time) { return }
            if correctSize(view, time: time) { return }
        }

        if isMeasured || hasStandardSize, !isTouched {
            let views = scan
            if correctHeight(view, time: time) {
                // The table was wrong, not the page's place on it.
                if !isMeasured { scan = views }
                return
            }
        }
        defer { lean(image: image, camera: camera, time: time, isTouched: isTouched) }

        if isHeldByMarks, !showsPush(page, in: view) {
            stayOnMarks(page, view, image: image, camera: camera, time: time, isTouched: isTouched)
            return
        }

        // One side alone could be the edge of a sleeve or a ruler.
        guard let (solution, usedSides) = place(start, in: view) else {
            status = .holding
            nearbyProposal = nil
            scan.pause()
            if findByPrint(image: image, camera: camera, time: time) { return }
            searchTable(image: image, camera: camera, time: time)
            return
        }
        status = .following
        mismatch = solution.mismatch
        lastShift = solution.page.largestCornerDistance(to: page)

        // Without all sides agreeing, a large shift isn't believable.
        if usedSides < sides.filter(\.isGood).count, lastShift >= Limits.smallShift {
            status = .holding
            nearbyProposal = nil
            scan.pause()
            if findByPrint(image: image, camera: camera, time: time) { return }
            searchTable(image: image, camera: camera, time: time)
            return
        }

        // The edges want the page far away. The print knows whether that's true.
        if lastShift >= Limits.push, findByPrint(image: image, camera: camera, time: time) { return }

        // Two sides still fit when the page is slid along them, and the fold hides
        // a third. So the print is asked now and then when a side is missing.
        let isPartlySeen = !sides.allSatisfy(\.isClear)
        if isPartlySeen, printProposal != nil || time < printMovingUntil || time - lastPrintLook >= Limits.printCheckInterval,
           findByPrint(image: image, camera: camera, time: time, atLeast: Limits.smallShift) { return }

        // Two sides that fit can be anything, and so can edges that never come to
        // rest. Look around whether the page is elsewhere.
        restlessSince = lastShift < Limits.restlessShift ? nil : restlessSince ?? time
        let isRestless = isMeasured && time - (restlessSince ?? time) > Limits.timeUntilRestless
        let isGone = visiblePoints < Limits.pointsWhenGone
        let isDoubtful = isMeasured
            && (visiblePoints < Limits.pointsWhenDoubtful || !sides.allSatisfy(\.isClear)
                || sides.contains(where: \.isThinLine))
            && time - lastSearch > Limits.doubtfulSearchInterval
        if isGone || isRestless || isDoubtful {
            let hasMoved = searchTable(image: image, camera: camera, time: time, isRestless: isRestless)
            if hasMoved || foundProposal != nil && isGone {
                status = hasMoved ? .following : .holding
                return
            }
        } else if visiblePoints >= Limits.pointsWhenDoubtful, sides.allSatisfy(\.isClear) {
            foundProposal = nil
            searchesInVain = 0
        }

        // The hand that pushes the paper covers one side, so three are enough.
        if followPush(to: solution.page, isCertain: view.sides.filter(\.isClear).count >= 3, time: time) {
            return
        }
        lastSeen = time
        if isMeasured, usedSides >= 3, lastShift < Limits.smallShift / 2 { outline.learn(sides, of: solution.page, camera: camera) }
        if lastShift < Limits.smallShift {
            // Close to the limit, looks can fall on both sides of it.
            if lastShift < Limits.smallShift * 0.75 { nearbyProposal = nil }
            correct(page, towards: solution.page)
            collect(image: image, camera: camera)
        } else {
            steadier = Steadier()
            consider(solution.page, as: \.nearbyProposal, time: time)
        }
    }

    /// Follows a corner or an edge that is folded or lifted. While one is lifted,
    /// only the part of the outline that lies still may move the page: the print
    /// on the paper and the other edges go along with the hand. Returns true then.
    private mutating func followBend(image: GrayImage, camera: CameraView, time: Double, hand: [Bool]?, isTouched: Bool) -> Bool {
        guard let page, isMeasured || hasStandardSize, !finder.isSensitive,
              contrast ?? 0 > Limits.contrastForFold, time >= movingUntil, !liftWatch.isMeasuring(at: time)
        else {
            // A fold goes along with a paper that's being pushed.
            bend.reset(keepsFolds: time < movingUntil || liftWatch.isMeasuring(at: time))
            return false
        }
        let wasLifted = bend.isLifted
        bend.look(at: page, image: image, camera: camera, finder: finder, hand: hand, print: printMemory,
                  isFaint: contrast ?? 0 <= Limits.contrastForLean)
        if bend.isHeld || !wasLifted { lastHeld = time }
        guard bend.isLifted, time - lastHeld < Limits.timeWithoutHold else {
            if bend.isLifted { bend.reset() }
            liftWatch.liesFlat()
            return false
        }
        // The page isn't measured during a lift, so a false one must not last.
        if liftWatch.isDoubtful(bend.offsets, time: time, isAlone: hand != nil && !isTouched) {
            bend.reset(keepsFolds: true)
            return false
        }
        status = .following
        lastSeen = time
        nearbyProposal = nil
        farProposal = nil
        foundProposal = nil
        restlessSince = nil
        scan.pause()
        sides = finder.findSides(of: page, in: image, camera: camera, searchDistance: PageFitter.search)
        let pose = bend.pageShift.applied(to: page.pose)
        lastShift = 0
        scan.pageMoved(from: page.pose, to: pose)
        marksPose = marksPose.carried(from: page.pose, to: pose)
        self.page?.pose = pose
        return true
    }

    /// Two places that look alike, such as the paper and a frame printed on it,
    /// would make the picture jump to and fro. The page only goes back to a place
    /// that it has just left if there's plainly nothing where it is now.
    private mutating func isJumpingBack(to new: Page, time: Double) -> Bool {
        guard let page, new.largestCornerDistance(to: page) > Limits.jump else { return false }
        leftPlaces.removeAll { time - $0.time > Limits.timeToGoBack }
        return visiblePoints >= Limits.pointsWhenGone
            && leftPlaces.contains { $0.page.largestCornerDistance(to: new) < Limits.jump / 2 }
    }

    /// Whether the edges clearly say that the paper is somewhere else.
    private func showsPush(_ page: Page, in view: PageSolver.View) -> Bool {
        guard view.sides.filter(\.isClear).count >= 3, let (solution, usedSides) = place(page, in: view) else {
            return false
        }
        return usedSides == view.sides.filter(\.isGood).count
            && solution.page.largestCornerDistance(to: page) >= Limits.push
    }

    /// The marks say that the paper lies still. The edges only move the page
    /// slowly against them, and hardly at all while a hand is there.
    private mutating func stayOnMarks(
        _ page: Page, _ view: PageSolver.View, image: GrayImage, camera: CameraView,
        time: Double, isTouched: Bool
    ) {
        status = .following
        lastSeen = time
        nearbyProposal = nil
        farProposal = nil
        foundProposal = nil
        searchesInVain = 0
        restlessSince = nil
        guard let (solution, _) = place(page, in: view), view.sides.filter(\.isClear).count >= 3 else {
            scan.pause()
            lastShift = marks?.lastShift ?? 0
            return
        }
        mismatch = solution.mismatch
        lastShift = solution.page.largestCornerDistance(to: page)
        if lastShift < Limits.smallShift / 2 { outline.learn(sides, of: solution.page, camera: camera) }
        // A hand can bend an edge for a moment. If the edges insist, the marks were
        // put down in the wrong place, for example while ARKit had lost the room.
        let isAgainstMarks = lastShift >= Limits.againstMarks
            && view.sides.filter(\.isClear).count == view.sides.filter(\.isGood).count
        againstMarksSince = isAgainstMarks ? againstMarksSince ?? time : nil
        let edgesInsist = time - (againstMarksSince ?? time) > Limits.timeAgainstMarks
        correct(
            page, towards: solution.page,
            share: isTouched && !edgesInsist ? Limits.edgesNextToHand : Limits.edgesNextToMarks,
            // What the marks can't see, only the edges know.
            shareOfTurn: marks?.seesTurn == true ? nil : 1
        )
        if lastShift < Limits.smallShift {
            collect(image: image, camera: camera)
        } else {
            scan.pause()
        }
    }

    /// The edges don't say where the page is, such as when a fold and a hand hide
    /// two of them. What's printed and drawn on the page often does.
    private mutating func findByPrint(image: GrayImage, camera: CameraView, time: Double, atLeast: Float = 0) -> Bool {
        // Three clear edges keep up with a push better than the print does.
        let hasEdges = sides.filter(\.isClear).count >= 3
        let isChasing = time < printMovingUntil && !hasEdges
        guard let page, isMeasured, time > lastPrintLook,
              isChasing || printProposal != nil || time - lastPrintLook >= Limits.printInterval else { return false }
        lastPrintLook = time
        guard let shift = printMemory.find(near: page, image: image, camera: camera) else {
            printProposal = nil
            return false
        }
        var found = page
        found.pose = shift.applied(to: page.pose)
        guard found.largestCornerDistance(to: page) >= atLeast else {
            printProposal = nil
            return false
        }
        // Twice, because one look can be wrong. A page that's still being pushed is
        // a bit further on the second time, and from then on every look counts.
        if isChasing || printProposal.map({ $0.page.largestCornerDistance(to: found) < (hasEdges ? Limits.smallShift : Limits.printStep) }) == true {
            if found.largestCornerDistance(to: page) >= Limits.smallShift { printMovingUntil = time + Limits.pushEnds }
            // Print is good to half a millimetre, edges are better where they show.
            let seen = finder.findSides(of: found, in: image, camera: camera, searchDistance: PageFitter.search)
            if seen.filter(\.isClear).count >= 3,
               let (exact, _) = place(found, in: PageSolver.View(camera: camera, sides: seen)),
               exact.page.largestCornerDistance(to: found) < Limits.edgesNextToPrint {
                found = exact.page
                isRoughlyPlaced = false
            } else {
                isRoughlyPlaced = true
            }
            carry(to: found, time: time)
            printProposal = nil
            steadier = Steadier()
            status = .following
            lastSeen = time
            return true
        }
        printProposal = Proposal(page: found, firstSeen: time, count: 1)
        return false
    }

    /// Remembers what's on the page while there's no doubt about its place.
    private mutating func learnPrint(image: GrayImage, camera: CameraView, time: Double, hand: [Bool]?) {
        guard let page, isMeasured, status == .following, lastShift < Limits.smallShift / 2, bend.isFlat,
              mismatch < Limits.mismatch, visiblePoints >= Limits.pointsWhenGone,
              // A corner may just have been folded over.
              Float(visiblePoints) > Limits.fewerThanUsual * usualPoints, !bend.showsCrease,
              time - lastPrintLesson >= Limits.printLessonInterval
        else { return }
        lastPrintLesson = time
        printMemory.learn(page, image: image, camera: camera, hand: hand)
    }

    /// Keeps up with a paper that somebody is pushing right now. Returns false
    /// if the page lies still.
    private mutating func followPush(to new: Page, isCertain: Bool, time: Double) -> Bool {
        guard isCertain else { return false }

        // Once it moves, every step counts, or the picture would go in jerks.
        if time < movingUntil, let page, lastShift >= Limits.stepOfPush {
            let step = Shift(from: page.pose, to: new.pose)
            if step.size > Limits.slowestPush * Float(time - lastSeen) {
                push(to: new, time: time)
                return true
            }
            // It's coming to rest. The rest is a correction like any other.
            speed = Shift()
            if lastShift < Limits.smallShift { return false }
        }
        // Somebody who has just pushed it often does it again.
        if time < movingUntil + Limits.pushAgain, lastShift >= Limits.smallShift, sides.allSatisfy(\.isClear) {
            push(to: new, time: time)
            return true
        }
        guard lastShift >= Limits.push else { return false }
        pushSeen = time

        // Twice in a row, so that one bad look can't start it.
        if let nearbyProposal, new.largestCornerDistance(to: nearbyProposal.page) < lastShift {
            push(to: new, time: time)
        } else {
            nearbyProposal = Proposal(page: new, firstSeen: time, count: 1)
        }
        return true
    }

    /// Fits the page to the sides that agree with each other. A shadow next to
    /// one side can look like an edge, so that side may be left out.
    private func place(_ page: Page, in view: PageSolver.View) -> (PageSolver.Solution, usedSides: Int)? {
        let choices = [view] + view.sides.indices.map { left in
            var other = view
            other.sides.remove(at: left)
            return other
        }
        func fit(_ choice: PageSolver.View) -> (PageSolver.Solution, Int)? {
            guard showsCorner(choice.sides),
                  let solution = solver.solve(page, views: [choice], freedom: .place),
                  solution.mismatch < mostMismatch(of: choice.sides)
            else { return nil }
            return (solution, choice.sides.filter(\.isGood).count)
        }
        if let all = fit(view) { return all }
        // A frame printed near one edge agrees with two others as well as the real
        // edge does. So leave out the side that looks least like the paper's edge.
        return choices.dropFirst()
            .sorted { a, b in
                a.sides.map(\.lastingPoints).reduce(0, +) > b.sides.map(\.lastingPoints).reduce(0, +)
            }
            .lazy.compactMap(fit).first
    }

    /// The edge points that were seen in the last picture, of 160.
    private var visiblePoints: Int { sides.map(\.points.count).reduce(0, +) }

    private func mostMismatch(of sides: [EdgeFinder.Side]) -> Float {
        sides.filter(\.isClear).count >= 3 ? Limits.mismatchOfAllSides : Limits.mismatch
    }

    private mutating func correct(
        _ page: Page, towards new: Page, share: Float = 1, shareOfTurn: Float? = nil
    ) {
        if let step = steadier.step(towards: Shift(from: page.pose, to: new.pose)) {
            var part = step * share
            part.turn = step.turn * (shareOfTurn ?? share)
            let pose = part.applied(to: page.pose)
            // The rest of a push belongs to the push, so the old views go along.
            if isRoughlyPlaced { scan.pageMoved(from: page.pose, to: pose) }
            self.page?.pose = pose
        } else if sides.filter(\.isClear).count >= 3 {
            isRoughlyPlaced = false
        }
    }

    /// The first fit can stop at a wrong line. While all four sides are in plain
    /// view, the size may still change. Returns true if it did.
    private mutating func correctSize(_ view: PageSolver.View, time: Double) -> Bool {
        guard let page, view.sides.count == 4, view.sides.allSatisfy(\.isClear),
              let solution = solver.solve(page, views: [view], freedom: .placeAndSize),
              solution.mismatch < Limits.mismatch,
              max(abs(solution.page.width - page.width), abs(solution.page.height - page.height))
                > Limits.wrongSize
        else {
            sizeProposal = nil
            return false
        }
        consider(solution.page, as: \.sizeProposal, time: time)
        return sizeProposal == nil
    }

    /// On a pad, the paper lies about a centimetre above the table. Then it looks
    /// larger than it should, no place fits all four sides, and the page slides
    /// from one to the other. Returns true if the height changed.
    private mutating func correctHeight(_ view: PageSolver.View, time: Double) -> Bool {
        guard let page, view.sides.count == 4, view.sides.filter(\.isClear).count >= 3, view.sides.allSatisfy(\.isGood),
              let flat = solver.solve(page, views: [view], freedom: .place),
              flat.mismatch > Limits.mismatchAtRightHeight,
              let solution = solver.solve(page, views: [view], freedom: .placeAndDesk),
              solution.mismatch < Limits.betterAtRightHeight * flat.mismatch,
              solution.mismatch < Limits.mismatchAtRightHeight,
              abs(dot(solution.page.pose.center - page.pose.center, page.pose.normal)) < Limits.mostHeightChange
        else {
            heightProposal = nil
            return false
        }
        consider(solution.page, as: \.heightProposal, time: time)
        return heightProposal == nil
    }

    /// A sheet never lies quite flat on the table: it waves, or lies on something.
    /// Then no place on the table fits all four sides, but a slightly raised and
    /// tilted one does. It's approached slowly, because a hand changes it too.
    private mutating func lean(image: GrayImage, camera: CameraView, time: Double, isTouched: Bool) {
        // Faint edges are too easily confused with lines and shadows for this.
        guard let page, isMeasured, !finder.isSensitive, contrast ?? 0 > Limits.contrastForLean,
              time >= movingUntil, time - lastLean >= Limits.leanInterval, lastShift < Limits.smallShift
        else { return }
        lastLean = time
        // Without the learned curl, which would hide that the page lies askew.
        let seen = finder.findSides(of: page, in: image, camera: camera, searchDistance: PageFitter.search)
        guard seen.count == 4, seen.allSatisfy(\.isGood), seen.filter(\.isClear).count >= 2 else { return }
        let view = PageSolver.View(camera: camera, sides: seen)
        // Always seen from the measured plane, so that errors can't add up.
        let plane = measuredPlane ?? page.pose
        measuredPlane = plane
        var start = page
        start.pose = page.pose.laid(onto: plane.center, normal: plane.normal, seenFrom: camera.position)
        guard let flat = solver.solve(start, views: [view], freedom: .place),
              let askew = solver.solve(start, views: [view], freedom: .placeAndDesk) else { return }
        let new = askew.page.pose
        guard askew.mismatch < Limits.betterWithLean * flat.mismatch, askew.mismatch < Limits.mismatch,
              dot(new.normal, plane.normal) > Float(cos(Double(Limits.mostLean))),
              abs(dot(new.center - plane.center, plane.normal)) < Limits.mostLift else { return }

        // A hand's shadow moves one side, a tilted sheet several. So if the other
        // three fit as they are, the page isn't tilted.
        if isTouched {
            for side in seen.indices {
                var others = view
                others.sides.remove(at: side)
                if let fit = solver.solve(start, views: [others], freedom: .place),
                   fit.mismatch < Limits.betterWithoutSide * flat.mismatch { return }
            }
        }

        // Only the plane changes. Its middle stays where it's seen, so a shadow
        // that looks like an edge can't drag the picture along.
        let share = Limits.leanShare
        let normal = page.pose.normal + (new.normal - page.pose.normal) * share
        let height = dot(new.center - page.pose.center, page.pose.normal) * share
        let pose = page.pose.laid(
            onto: page.pose.center + page.pose.normal * height, normal: normal, seenFrom: camera.position
        )
        scan.pageMoved(from: page.pose, to: pose)
        marksPose = marksPose.carried(from: page.pose, to: pose)
        self.page?.pose = pose
    }

    /// True when two sides that meet in a corner can both be seen.
    private func showsCorner(_ sides: [EdgeFinder.Side]) -> Bool {
        sides.indices.contains { sides[$0].isGood && sides[($0 + 1) % sides.count].isGood }
    }

    /// Compares the page with four corners found from scratch. This catches a
    /// paper that was moved or turned further than `follow` looks.
    /// Returns false if the corners belong to something else.
    mutating func check(_ rough: Page, image: GrayImage, camera: CameraView, time: Double) -> Bool {
        // A lifted edge takes one or two corners along. More than that, and the
        // whole sheet was moved.
        if bend.isLifted, let page {
            let moved = zip(page.corners, rough.corners).filter { length($0 - $1) > Limits.cornerMoved }
            if moved.count < 3 { return true }
        }
        guard let page, let candidate = sameSheet(as: page, in: rough, image: image, camera: camera),
              let fitted = fitter.fit(candidate, image: image, camera: camera, freedom: .place)
        else { return false }

        if fitted.largestCornerDistance(to: page) > PageFitter.search / 2 {
            guard !isJumpingBack(to: fitted, time: time), let wait = timeBeforeJumping(to: fitted, time: time) else {
                farProposal = nil
                return false
            }
            let canSeePlace = canSeePlace
            consider(fitted, as: \.farProposal, time: time, for: wait)
            if self.page?.largestCornerDistance(to: page) ?? 0 > 0, !isOverlapping(page, fitted) {
                home = canSeePlace ? nil : page
            }
        } else {
            farProposal = nil
        }
        return true
    }

    /// Recognizes the known sheet in a rough page, by its shape. The sheet may
    /// have been turned, or lie a little higher or lower than before.
    private func sameSheet(
        as page: Page,
        in rough: Page,
        image: GrayImage,
        camera: CameraView
    ) -> Page? {
        let isTurned = (rough.width > rough.height) != (page.width > page.height)
        var result = (isTurned ? rough.turnedQuarter(towards: page.pose.up) : rough)
            .upright(like: page.pose.up)

        guard var scale = scale(of: result, comparedTo: page) else { return nil }

        if abs(scale - 1) > 0.03 {
            // Rough corners aren't exact enough to tell how far it was lifted.
            guard let exact = fitter.fit(result, image: image, camera: camera, freedom: .placeAndSize),
                  let exactScale = self.scale(of: exact, comparedTo: page)
            else { return nil }
            // A sheet that looks 5% too large has come 5% closer to the camera.
            result = exact
            scale = exactScale
            result.pose.center = camera.position + (result.pose.center - camera.position) / scale
        }
        result.width = page.width
        result.height = page.height
        return result
    }

    /// How much larger a sheet looks. Nil if its shape is different.
    private func scale(of sheet: Page, comparedTo page: Page) -> Float? {
        let widthScale = sheet.width / page.width
        let heightScale = sheet.height / page.height
        let scale = (widthScale * heightScale).squareRoot()
        let possibleScales: ClosedRange<Float> = 0.8...1.25
        return abs(widthScale / heightScale - 1) < 0.08 && possibleScales.contains(scale) ? scale : nil
    }

    /// Moves the page once the same new place has been seen for a moment, so
    /// that a passing hand or sleeve can't pull it away.
    private mutating func consider(
        _ newPage: Page,
        as kind: WritableKeyPath<PageTracker, Proposal?>,
        time: Double,
        for wait: Double = 0
    ) {
        guard var proposal = self[keyPath: kind],
              proposal.page.largestCornerDistance(to: newPage) < Limits.smallShift
        else {
            self[keyPath: kind] = Proposal(page: newPage, firstSeen: time, count: 1)
            return
        }
        proposal.count += 1
        self[keyPath: kind] = proposal

        if proposal.count >= Limits.looksBeforeMoving,
           time - proposal.firstSeen >= max(wait, Limits.timeBeforeMoving) {
            carry(to: newPage, time: time)
            steadier = Steadier()
            // A far proposal outlives a near one: a lifted sheet also looks as
            // if it had slid a little.
            nearbyProposal = nil
            if kind != \.nearbyProposal {
                farProposal = nil
                sizeProposal = nil
                heightProposal = nil
            }
        }
    }

    // MARK: - Measuring the paper

    /// Keeps a view if it shows the page clearly from a new direction, and
    /// measures the page again with everything collected so far.
    private mutating func collect(image: GrayImage, camera: CameraView) {
        guard let page,
              scan.add(sides, of: page, image: image, camera: camera, fitter: fitter),
              let measured = scan.measure(page)
        else { return }

        self.page = measured
        outline = PageOutlineShape()
        measuredPlane = nil
        marks = nil // They lie on the paper as it was measured before.
        steadier = Steadier()
        isMeasured = true
    }
}

extension PageTracker {
    /// For the tests: how many marks are in place, how many of them are unique,
    /// and how many are known.
    var marksInfo: String {
        "\(marks?.matchCount ?? 0)/\(marks?.uniqueMatchCount ?? 0) of \(marks?.provenCount ?? 0)"
    }
}
