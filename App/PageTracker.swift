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

    /// A new place for the page that has to be seen a few times first.
    private struct Proposal {
        var page: Page
        var count: Int
    }
    /// From `follow`: the page was pushed a little.
    private var nearbyProposal: Proposal?
    /// From `check`: the page is somewhere else.
    private var farProposal: Proposal?

    static let viewsNeeded = 4

    private enum Limits {
        static let firstSearch: Float = 0.025
        static let search: Float = 0.012
        /// Corrections below this are drift and applied smoothly. Larger ones
        /// mean that the paper was moved.
        static let smallShift: Float = 0.004
        static let smoothing: Float = 0.3
        /// Corrections below this are left alone, so the picture never trembles.
        static let tinyShift: Float = 0.0005
        static let mismatch: Float = 2.0
        static let looksBeforeMoving = 3
        static let mostViews = 12
        /// Degrees between two views before the second one adds anything.
        static let viewSpacing: Float = 6
        /// Degrees that the views must span to measure the size.
        static let viewSpan: Float = 18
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

    /// Compares the page with a new picture and corrects it.
    mutating func follow(image: GrayImage, camera: CameraView) {
        guard let page else { return }

        sides = finder.findSides(of: page, in: image, camera: camera, searchDistance: Limits.search)
        let view = PageSolver.View(camera: camera, sides: sides)

        guard sides.contains(where: \.isGood),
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
        } else if sides.filter(\.isGood).count >= 2 {
            consider(solution.page, as: \.nearbyProposal)
        }
    }

    /// Compares the page with four corners found from scratch. This catches a
    /// paper that was moved further than `follow` looks.
    mutating func check(_ rough: Page, image: GrayImage, camera: CameraView) {
        guard let page else { return }

        let sizeFits = abs(rough.width / page.width - 1) < 0.08
            && abs(rough.height / page.height - 1) < 0.08
        guard sizeFits else { return }

        var candidate = rough
        candidate.width = page.width
        candidate.height = page.height
        guard let fitted = fit(candidate, image: image, camera: camera, freedom: .place),
              fitted.largestCornerDistance(to: page) > Limits.search / 2
        else {
            farProposal = nil
            return
        }
        consider(fitted, as: \.farProposal)
    }

    /// Moves the page once the same new place has been seen a few times, so
    /// that a passing hand or sleeve can't pull it away.
    private mutating func consider(
        _ newPage: Page,
        as kind: WritableKeyPath<PageTracker, Proposal?>
    ) {
        var proposal = Proposal(page: newPage, count: 1)
        if let earlier = self[keyPath: kind],
           earlier.page.largestCornerDistance(to: newPage) < Limits.smallShift {
            proposal.count += earlier.count
        }
        self[keyPath: kind] = proposal

        if proposal.count >= Limits.looksBeforeMoving {
            page = newPage
            nearbyProposal = nil
            farProposal = nil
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
        guard let page,
              views.count < Limits.mostViews,
              view.sides.filter(\.isClear).count >= 3,
              view.sides.allSatisfy(\.isGood),
              views.allSatisfy({ angle(between: $0, and: view, at: page) > Limits.viewSpacing })
        else { return }

        views.append(view)

        let span = views.flatMap { a in views.map { angle(between: a, and: $0, at: page) } }.max() ?? 0
        guard views.count >= Self.viewsNeeded, span > Limits.viewSpan,
              let solution = solver.solve(page, views: views, freedom: .everything),
              solution.mismatch < Limits.mismatch
        else { return }

        self.page = solution.page
        isMeasured = true
    }

    private func angle(between a: PageSolver.View, and b: PageSolver.View, at page: Page) -> Float {
        let toA = normalized(a.camera.position - page.pose.center)
        let toB = normalized(b.camera.position - page.pose.center)
        return Float(acos(Double(min(1, max(-1, dot(toA, toB))))) * 180 / .pi)
    }
}
