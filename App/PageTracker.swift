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
        /// Corrections below this are left alone, so the picture never trembles.
        static let tinyShift: Float = 0.0005
        static let mismatch: Float = 2.0
        /// A new place must be seen this often and for this many seconds.
        static let looksBeforeMoving = 3
        static let timeBeforeMoving = 0.4
        static let mostViews = 12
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
        guard showsCorner(sides),
              let solution = solver.solve(page, views: [view], freedom: .place),
              solution.mismatch < Limits.mismatch
        else {
            status = .holding
            nearbyProposal = nil
            return
        }
        status = .following
        mismatch = solution.mismatch
        lastShift = solution.page.largestCornerDistance(to: page)

        if lastShift < Limits.smallShift {
            nearbyProposal = nil
            if lastShift > Limits.tinyShift {
                self.page = blend(page, towards: solution.page)
            }
            collect(view)
        } else {
            consider(solution.page, as: \.nearbyProposal, time: time)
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

    private func blend(_ old: Page, towards new: Page) -> Page {
        func mix(_ a: Vector, _ b: Vector) -> Vector {
            a + (b - a) * Limits.smoothing
        }
        var result = new
        result.pose.center = mix(old.pose.center, new.pose.center)
        result.pose.up = normalized(mix(old.pose.up, new.pose.up))
        result.pose.right = cross(result.pose.up, result.pose.normal)
        return result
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
              let solution = solver.solve(page, views: views, freedom: .everything),
              solution.mismatch < Limits.mismatch
        else { return }

        self.page = solution.page
        pageAtFirstView = solution.page
        isMeasured = true
    }

    private func angle(between a: PageSolver.View, and b: PageSolver.View, at page: Page) -> Float {
        let toA = normalized(a.camera.position - page.pose.center)
        let toB = normalized(b.camera.position - page.pose.center)
        return Float(acos(Double(min(1, max(-1, dot(toA, toB))))) * 180 / .pi)
    }
}
