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

    /// The corrections that the last looks asked for.
    private var recentShifts: [Shift] = []

    /// A slide over the desk in metres, and a turn in radians.
    private struct Shift {
        var right: Float = 0
        var up: Float = 0
        var turn: Float = 0

        init() {}

        init(from old: Page, to new: Page) {
            let move = new.pose.center - old.pose.center
            right = dot(move, old.pose.right)
            up = dot(move, old.pose.up)
            turn = -dot(new.pose.up, old.pose.right)
        }

        /// A turn counts as far as it moves the edge of a sheet, 15 cm out.
        var squaredSize: Float { right * right + up * up + turn * turn * 0.15 * 0.15 }
        var size: Float { squaredSize.squareRoot() }

        func applied(to page: Page) -> Page {
            var result = page
            result.pose.center += page.pose.right * right + page.pose.up * up
            result.pose.up = normalized(page.pose.up - page.pose.right * turn)
            result.pose.right = cross(result.pose.up, page.pose.normal)
            return result
        }

        static func combine(_ a: Shift, _ b: Shift, _ action: (Float, Float) -> Float) -> Shift {
            var result = Shift()
            result.right = action(a.right, b.right)
            result.up = action(a.up, b.up)
            result.turn = action(a.turn, b.turn)
            return result
        }
        static func + (a: Shift, b: Shift) -> Shift { combine(a, b, +) }
        static func - (a: Shift, b: Shift) -> Shift { combine(a, b, -) }
        static func * (a: Shift, factor: Float) -> Shift { combine(a, a) { value, _ in value * factor } }
        static func / (a: Shift, divisor: Float) -> Shift { a * (1 / divisor) }
    }

    static let viewsNeeded = 4

    private enum Limits {
        static let firstSearch: Float = 0.025
        static let search: Float = 0.012
        /// Corrections below this are drift and applied smoothly. Larger ones
        /// mean that the paper was moved.
        static let smallShift: Float = 0.004
        /// A size that is off by more than this was a wrong first fit.
        static let wrongSize: Float = 0.003
        static let smoothing: Float = 0.3
        /// How many looks have to agree before the page moves. A look takes 0.06 s.
        static let looksToCompare = 12
        static let fewestLooks = 4
        /// Corrections below this are left alone, so the picture never trembles.
        static let tinyShift: Float = 0.0005
        static let mismatch: Float = 2.0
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
        recentShifts = []
        nearbyProposal = nil
        farProposal = nil
        sizeProposal = nil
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
            return
        }
        status = .following
        mismatch = solution.mismatch
        lastShift = solution.page.largestCornerDistance(to: page)

        // Without all sides agreeing, a large shift isn't believable.
        if usedSides < sides.filter(\.isGood).count, lastShift >= Limits.smallShift {
            status = .holding
            nearbyProposal = nil
            return
        }

        if lastShift < Limits.smallShift {
            nearbyProposal = nil
            correct(page, towards: solution.page)
            collect(view)
        } else {
            recentShifts = []
            consider(solution.page, as: \.nearbyProposal, time: time)
        }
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
               solution.mismatch < Limits.mismatch {
                return (solution, choice.sides.filter(\.isGood).count)
            }
        }
        return nil
    }

    /// Every look is off by a millimetre or so, each time in another direction.
    /// Moving along with that would make the picture tremble. So the page only
    /// moves when the last looks agree on where it should go.
    private mutating func correct(_ page: Page, towards new: Page) {
        let shift = Shift(from: page, to: new)
        recentShifts.append(shift)
        if recentShifts.count > Limits.looksToCompare {
            recentShifts.removeFirst()
        }
        guard recentShifts.count >= Limits.fewestLooks else { return }

        let count = Float(recentShifts.count)
        let mean = recentShifts.reduce(Shift(), +) / count
        let spread = (recentShifts.map { ($0 - mean).squaredSize }.reduce(0, +) / count).squareRoot()
        let doubt = 2 * spread / count.squareRoot()
        guard mean.size > max(Limits.tinyShift, doubt) else { return }

        let step = mean * Limits.smoothing
        self.page = step.applied(to: page)
        // What was seen before is now that much closer.
        recentShifts = recentShifts.map { $0 - step }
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
            recentShifts = []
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
              let measured = solver.solve(page, views: views, freedom: .everything),
              measured.mismatch < Limits.mismatch
        else { return }
        let solution = withStandardSize(measured) ?? measured

        self.page = solution.page
        recentShifts = []
        pageAtFirstView = solution.page
        isMeasured = true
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
