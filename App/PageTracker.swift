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

    var viewCount: Int { views.count }

    private let finder = EdgeFinder()
    private let solver = PageSolver()
    private var views: [PageSolver.View] = []
    /// How many views the size was measured from.
    private var viewsOfSize = 0
    /// Where the page was when the first of the views was kept.
    private var pageAtFirstView: Page?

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

    private var steadier = Steadier()

    /// Until when a page that is being pushed is followed without waiting.
    private var movingUntil = -Double.infinity
    private var lastSearch = -Double.infinity
    /// Searches since the page was last seen.
    private var searchesInVain = 0
    /// From `searchTable`: the page was found somewhere else.
    private var foundProposal: Proposal?

    static let viewsNeeded = 4

    private enum Limits {
        static let firstSearch: Float = 0.025
        static let search: Float = 0.012
        /// Corrections below this are drift and applied smoothly. Larger ones
        /// mean that the paper was moved.
        static let smallShift: Float = 0.004
        /// A size that is off by more than this was a wrong first fit.
        static let wrongSize: Float = 0.003
        static let mismatch: Float = 2.0
        /// Paper curls and its measured size is a little off, which shows most
        /// after it was moved. All sides together may be this far off.
        static let mismatchOfAllSides: Float = 4.0
        /// A shift this large that all sides agree on is a paper being pushed.
        static let push: Float = 0.007
        /// Seconds without a push until the page counts as lying still again.
        static let pushEnds = 0.3
        /// Seconds between two searches over the whole table.
        static let searchInterval = 0.09
        /// The same while nothing is found, to spare the battery.
        static let slowSearchInterval = 0.4
        /// A place on the table needs this many edge points, of 160.
        static let pointsToBelieve = 110
        /// With fewer than this, the page may not be where it was.
        static let pointsWhenGone = 80
        /// Seconds that a place must be seen if it doesn't touch the old one.
        /// It could be another sheet, while an arm covers this one.
        static let timeBeforeJumping = 0.8
        /// A new place must be seen this often and for this many seconds.
        static let looksBeforeMoving = 3
        static let timeBeforeMoving = 0.4
        static let mostViews = 12
        /// How far off a measured size can be, as a share.
        static let sizeError: Float = 0.05
        /// Degrees between two views before the second one adds anything.
        static let viewSpacing: Float = 6
        /// Degrees that the views must span to measure the size.
        static let viewSpan: Float = 18
        /// Views are dropped when the page has slid further than this since.
        static let slideBetweenViews: Float = 0.003
    }

    // MARK: - Finding the page

    /// Starts from a rough page. Returns false if its edges aren't really there.
    mutating func start(with rough: Page, image: GrayImage, camera: CameraView) -> Bool {
        guard let fitted = fit(rough, image: image, camera: camera, freedom: .placeAndSize) else {
            return false
        }
        self = PageTracker()
        page = fitted
        status = .following
        return true
    }

    init() {}

    /// Continues with a page that is known already, in a replay.
    init(knownPage: Page) {
        page = knownPage
        status = .following
        isMeasured = true
        viewsOfSize = 6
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
        views = []
        steadier = Steadier()
        nearbyProposal = nil
        farProposal = nil
        sizeProposal = nil
        foundProposal = nil
        movingUntil = -.infinity
    }

    /// Fits a page to the edges in one picture. At least three sides must show.
    private func fit(
        _ rough: Page,
        image: GrayImage,
        camera: CameraView,
        freedom: PageSolver.Freedom
    ) -> Page? {
        var result = rough
        for searchDistance in [Limits.firstSearch, Limits.search, Limits.search / 2] {
            let found = finder.findSides(
                of: result, in: image, camera: camera, searchDistance: searchDistance
            )
            guard found.filter(\.isGood).count >= 3 else { return nil }

            let view = PageSolver.View(camera: camera, sides: found)
            guard let solution = solver.solve(result, views: [view], freedom: freedom),
                  solution.mismatch < Limits.mismatch * 2
            else { return nil }
            result = solution.page
        }
        return result
    }

    // MARK: - Finding a page that was moved

    /// A place for the page, and how much of its edges can be seen there.
    struct Sighting {
        var page: Page
        /// The edge points that agree, of 160.
        var points: Int
        var clearSides: Int
        var mismatch: Float
    }

    /// Looks for the known sheet on the whole table.
    func search(from page: Page, image: GrayImage, camera: CameraView) -> Sighting? {
        PageSearch().findPlaces(for: page, in: image, camera: camera)
            .compactMap { rough in
                fit(rough, image: image, camera: camera, freedom: .place).map {
                    sighting(of: $0, image: image, camera: camera)
                }
            }
            .max { $0.points < $1.points }
    }

    private func sighting(of page: Page, image: GrayImage, camera: CameraView) -> Sighting {
        let sides = finder.findSides(of: page, in: image, camera: camera, searchDistance: Limits.search / 2)
        let solution = solver.solve(page, views: [.init(camera: camera, sides: sides)], freedom: .place)
        return Sighting(
            page: solution?.page ?? page,
            points: sides.map(\.points.count).reduce(0, +),
            clearSides: sides.filter(\.isClear).count,
            mismatch: solution?.mismatch ?? .infinity
        )
    }

    /// The page isn't where it was, so somebody may have moved it. Moves the
    /// page and returns true if it can be seen clearly in another place.
    @discardableResult
    private mutating func searchTable(image: GrayImage, camera: CameraView, time: Double) -> Bool {
        let interval = foundProposal == nil && searchesInVain > 5
            ? Limits.slowSearchInterval : Limits.searchInterval
        guard let page, time - lastSearch >= interval else { return false }
        lastSearch = time
        searchesInVain += 1

        guard let found = search(from: page, image: image, camera: camera),
              found.points >= max(Limits.pointsToBelieve, visiblePoints + 30), found.clearSides >= 3,
              found.mismatch < Limits.mismatchOfAllSides,
              found.page.largestCornerDistance(to: page) > Limits.search / 2
        else { return false } // One bad picture doesn't undo what was seen before.

        // A page that is still being pushed is a bit further on in every look.
        guard let earlier = foundProposal, time - earlier.firstSeen < 2,
              earlier.page.largestCornerDistance(to: found.page) < 0.08
        else {
            foundProposal = Proposal(page: found.page, firstSeen: time, count: 1)
            return false
        }
        foundProposal?.page = found.page

        // Two sheets can't lie on top of each other, so this must be ours.
        let distance = length(found.page.pose.center - page.pose.center)
        let isOverlapping = distance < min(page.width, page.height) * 0.8
        let isGone = !sides.contains(where: \.isClear)
        if isOverlapping || (isGone && time - earlier.firstSeen >= Limits.timeBeforeJumping) {
            move(to: found.page)
            movingUntil = time + Limits.pushEnds
            status = .following
            return true
        }
        return false
    }

    private mutating func move(to newPage: Page) {
        page = newPage
        steadier = Steadier()
        nearbyProposal = nil
        farProposal = nil
        sizeProposal = nil
        foundProposal = nil
        views = [] // They showed the page in its old place.
    }

    // MARK: - Following the page

    /// Compares the page with a new picture and corrects it. `time` is in seconds.
    mutating func follow(image: GrayImage, camera: CameraView, time: Double) {
        guard let page else { return }

        sides = finder.findSides(of: page, in: image, camera: camera, searchDistance: Limits.search)
        let view = PageSolver.View(camera: camera, sides: sides)

        if !isMeasured, correctSize(view, time: time) { return }

        // One side alone could be the edge of a sleeve or a ruler.
        guard let (solution, usedSides) = place(page, in: view) else {
            status = .holding
            nearbyProposal = nil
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
            searchTable(image: image, camera: camera, time: time)
            return
        }

        // Two sides that fit can be anything. Look around whether the page is elsewhere.
        if visiblePoints < Limits.pointsWhenGone {
            let hasMoved = searchTable(image: image, camera: camera, time: time)
            if hasMoved || foundProposal != nil {
                status = hasMoved ? .following : .holding
                return
            }
        } else {
            foundProposal = nil
            searchesInVain = 0
        }

        if followPush(to: solution.page, isCertain: usedSides == 4 && view.sides.allSatisfy(\.isClear), time: time) {
            return
        }
        if lastShift < Limits.smallShift {
            nearbyProposal = nil
            correct(page, towards: solution.page)
            collect(view)
        } else {
            steadier = Steadier()
            consider(solution.page, as: \.nearbyProposal, time: time)
        }
    }

    /// Keeps up with a paper that somebody is pushing right now. Returns false
    /// if the page lies still.
    private mutating func followPush(to new: Page, isCertain: Bool, time: Double) -> Bool {
        guard isCertain, lastShift >= Limits.smallShift else { return false }

        if time < movingUntil {
            move(to: new)
            movingUntil = time + Limits.pushEnds
            return true
        }
        guard lastShift >= Limits.push else { return false }

        // Twice in a row, so that one bad look can't start it.
        if let nearbyProposal, new.largestCornerDistance(to: nearbyProposal.page) < lastShift {
            move(to: new)
            movingUntil = time + Limits.pushEnds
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
        for choice in choices where showsCorner(choice.sides) {
            if let solution = solver.solve(page, views: [choice], freedom: .place),
               solution.mismatch < mostMismatch(of: choice.sides) {
                return (solution, choice.sides.filter(\.isGood).count)
            }
        }
        return nil
    }

    /// The edge points that were seen in the last picture, of 160.
    private var visiblePoints: Int { sides.map(\.points.count).reduce(0, +) }

    private func mostMismatch(of sides: [EdgeFinder.Side]) -> Float {
        sides.count == 4 && sides.allSatisfy(\.isClear) ? Limits.mismatchOfAllSides : Limits.mismatch
    }

    private mutating func correct(_ page: Page, towards new: Page) {
        if let step = steadier.step(towards: Shift(from: page.pose, to: new.pose)) {
            self.page?.pose = step.applied(to: page.pose)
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

    /// True when two sides that meet in a corner can both be seen.
    private func showsCorner(_ sides: [EdgeFinder.Side]) -> Bool {
        sides.indices.contains { sides[$0].isGood && sides[($0 + 1) % sides.count].isGood }
    }

    /// Compares the page with four corners found from scratch. This catches a
    /// paper that was moved or turned further than `follow` looks.
    /// Returns false if the corners belong to something else.
    mutating func check(_ rough: Page, image: GrayImage, camera: CameraView, time: Double) -> Bool {
        guard let page, let candidate = sameSheet(as: page, in: rough, image: image, camera: camera),
              let fitted = fit(candidate, image: image, camera: camera, freedom: .place)
        else { return false }

        if fitted.largestCornerDistance(to: page) > Limits.search / 2 {
            consider(fitted, as: \.farProposal, time: time)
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
        var result = isTurned ? rough.turnedQuarter(towards: page.pose.up) : rough

        guard var scale = scale(of: result, comparedTo: page) else { return nil }

        if abs(scale - 1) > 0.03 {
            // Rough corners aren't exact enough to tell how far it was lifted.
            guard let exact = fit(result, image: image, camera: camera, freedom: .placeAndSize),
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
        time: Double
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
           time - proposal.firstSeen >= Limits.timeBeforeMoving {
            page = newPage
            steadier = Steadier()
            // A far proposal outlives a near one: a lifted sheet also looks as
            // if it had slid a little.
            nearbyProposal = nil
            if kind != \.nearbyProposal {
                farProposal = nil
                sizeProposal = nil
            }
            views = [] // They showed the page in its old place.
        }
    }

    // MARK: - Measuring the paper

    /// Keeps a view if it shows the page clearly from a new direction, and
    /// measures the page again with everything collected so far.
    private mutating func collect(_ view: PageSolver.View) {
        guard let page else { return }

        if let first = pageAtFirstView, page.largestCornerDistance(to: first) > Limits.slideBetweenViews {
            views = []
        }
        guard
            views.count < Limits.mostViews,
            view.sides.filter(\.isClear).count >= 3,
            view.sides.allSatisfy(\.isGood),
            views.allSatisfy({ angle(between: $0, and: view, at: page) > Limits.viewSpacing })
        else { return }

        if views.isEmpty {
            pageAtFirstView = page
        }
        views.append(view)

        let span = views.flatMap { a in views.map { angle(between: a, and: $0, at: page) } }.max() ?? 0
        guard views.count >= Self.viewsNeeded, span > Limits.viewSpan,
              let solution = measure(page), solution.mismatch < Limits.mismatch
        else { return }

        self.page = solution.page
        steadier = Steadier()
        pageAtFirstView = solution.page
        isMeasured = true
    }

    /// The size only changes when it's based on at least as many views as before.
    /// After the paper was moved, the first few views only place it.
    private mutating func measure(_ page: Page) -> PageSolver.Solution? {
        guard views.count >= viewsOfSize else {
            return solver.solve(page, views: views, freedom: .placeAndDesk)
        }
        guard let measured = solver.solve(page, views: views, freedom: .everything) else { return nil }
        if measured.mismatch < Limits.mismatch {
            viewsOfSize = views.count
        }
        return withStandardSize(measured) ?? measured
    }

    /// Most sheets are Letter, A4 or another standard size. If one of them
    /// explains the views about as well as the measured size, it's that one,
    /// which also gives the height of the desk more exactly.
    private func withStandardSize(_ measured: PageSolver.Solution) -> PageSolver.Solution? {
        measured.page.nearbyStandardSizes(tolerance: Limits.sizeError)
            .compactMap { solver.solve($0, views: views, freedom: .placeAndDesk) }
            .filter { $0.mismatch < measured.mismatch * 1.25 + 0.15 }
            .min { $0.mismatch < $1.mismatch }
    }

    private func angle(between a: PageSolver.View, and b: PageSolver.View, at page: Page) -> Float {
        let toA = normalized(a.camera.position - page.pose.center)
        let toB = normalized(b.camera.position - page.pose.center)
        return Float(acos(Double(min(1, max(-1, dot(toA, toB))))) * 180 / .pi)
    }
}
