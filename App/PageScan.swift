import Foundation

/// The views of the page from different directions. Together they tell its
/// exact size and how the table lies, so the picture fits from everywhere.
///
/// The screen shows them as a small drawing with four places to go to.
struct PageScan {
    enum Zone: String, CaseIterable {
        case front, left, right, above

        var name: String { rawValue.capitalized }
    }

    /// What the screen shows of the scan.
    struct State: Equatable {
        var doneZones: Set<Zone> = []
        /// The zone the phone is in now, and how far its picture is, from 0 to 1.
        var current: Zone?
        var progress: Float = 0

        var isComplete: Bool { doneZones.count == Zone.allCases.count }

        /// Whether the phone is somewhere that has no picture yet.
        var isAtOpenZone: Bool { current.map { !doneZones.contains($0) } ?? false }

        /// Where to go next. The order makes one walk around and over the page.
        var nextZone: Zone? {
            [.front, .left, .above, .right].first { !doneZones.contains($0) }
        }

        /// The zone to hold still in, or else the one to go to.
        var wantedZone: Zone? { isAtOpenZone ? current : nextZone }
    }

    /// Where the phone is, seen from the page. Both are in degrees.
    struct Direction: Equatable {
        /// 0 is in front of the page's lower side, positive is to the right.
        var around: Float
        /// 0 is straight above, 90 is level with the table.
        var down: Float

        init(around: Float, down: Float) {
            self.around = around
            self.down = down
        }

        init(of position: Vector, from page: Page) {
            let toPhone = position - page.pose.center
            let right = dot(toPhone, page.pose.right)
            let front = -dot(toPhone, page.pose.up)
            let above = dot(toPhone, page.pose.normal)
            let sideways = (right * right + front * front).squareRoot()
            around = Float(atan2(Double(right), Double(front))) * 180 / .pi
            down = Float(atan2(Double(sideways), Double(above))) * 180 / .pi
        }

        var zone: Zone? {
            if down < 24 { return .above }
            guard down < 75 else { return nil } // From so low the page is a thin line.
            if abs(around) < 28 { return .front }
            if abs(around) < 40 || abs(around) > 125 { return nil }
            return around < 0 ? .left : .right
        }
    }

    /// One picture that was kept.
    private struct View {
        var camera: CameraView
        /// The edges that were found while expecting the page as it is known.
        var sides: [EdgeFinder.Side]
        /// The edges that were found while expecting each standard size.
        var standardSides: [String: [EdgeFinder.Side]]
    }

    private(set) var state = State()
    var viewCount: Int { views.count }

    private var views: [View] = []
    private var goodLooks = 0
    /// How many views the size was measured from.
    private var viewsOfSize = 0
    private let solver = PageSolver()

    private enum Limits {
        /// Good looks in a row until a zone counts, about 0.4 seconds.
        static let looksForZone = 12
        static let mostViews = 16
        /// Degrees between two views before the second one adds anything.
        static let viewSpacing: Float = 6
        /// Degrees that the views must span to measure the size.
        static let viewSpan: Float = 18
        static let mostMismatch: Float = 2
        /// How far off a measured size can be, as a share.
        static let sizeError: Float = 0.06
    }

    static let viewsNeeded = 4

    init() {}

    /// For a page whose size is known already, in a replay.
    init(viewsOfSize: Int) {
        self.viewsOfSize = viewsOfSize
    }

    /// Takes in a look at the page. Returns true if it was kept as a new view.
    mutating func add(
        _ sides: [EdgeFinder.Side], of page: Page, image: GrayImage, camera: CameraView,
        fitter: PageFitter
    ) -> Bool {
        let zone = Direction(of: camera.position, from: page).zone
        if zone != state.current {
            state.current = zone
            goodLooks = 0
        }
        guard sides.count == 4, sides.allSatisfy(\.isGood), sides.filter(\.isClear).count >= 3 else {
            goodLooks = 0
            state.progress = 0
            return false
        }
        goodLooks += 1

        var finishesZone = false
        if let zone, !state.doneZones.contains(zone) {
            state.progress = min(1, Float(goodLooks) / Float(Limits.looksForZone))
            finishesZone = goodLooks >= Limits.looksForZone
        } else {
            state.progress = 0
        }
        let isNew = views.count < Limits.mostViews
            && views.allSatisfy { angle(from: $0.camera, to: camera, at: page) > Limits.viewSpacing }
        guard finishesZone || isNew else { return false }

        if finishesZone, let zone {
            state.doneZones.insert(zone)
        }
        var standardSides: [String: [EdgeFinder.Side]] = [:]
        for sheet in fitter.standardSheets(near: page, image: image, camera: camera)
        where sheet.showsAllSides {
            standardSides[sheet.page.standardSize?.name ?? ""] = sheet.sides
        }
        views.append(View(camera: camera, sides: sides, standardSides: standardSides))
        return true
    }

    /// Nothing can be seen well enough right now.
    mutating func pause() {
        goodLooks = 0
        state.progress = 0
    }

    /// The paper was moved over the table. The phone's old places are moved
    /// along with it, so that the views still show the page where it is.
    mutating func pageMoved(from old: PicturePose, to new: PicturePose) {
        func moved(_ direction: Vector) -> Vector {
            new.right * dot(direction, old.right) + new.up * dot(direction, old.up)
                + new.normal * dot(direction, old.normal)
        }
        for i in views.indices {
            let camera = views[i].camera
            views[i].camera.position = new.center + moved(camera.position - old.center)
            views[i].camera.right = moved(camera.right)
            views[i].camera.down = moved(camera.down)
            views[i].camera.forward = moved(camera.forward)
        }
    }

    /// Measures the page with all views. Nil if they don't tell enough yet.
    mutating func measure(_ page: Page) -> Page? {
        let span = views.flatMap { a in
            views.map { angle(from: a.camera, to: $0.camera, at: page) }
        }.max() ?? 0
        guard views.count >= Self.viewsNeeded, span > Limits.viewSpan else { return nil }

        let all = views.map { PageSolver.View(camera: $0.camera, sides: $0.sides) }
        // A size only changes when it's based on at least as many views as before,
        // and a standard one that was measured stays.
        let isSettled = viewsOfSize > 0 && page.standardSize != nil
        guard views.count >= viewsOfSize, !isSettled else {
            return solver.solve(page, views: all, freedom: .placeAndDesk)
                .flatMap { $0.mismatch < 2 * Limits.mostMismatch ? $0.page : nil }
        }
        let measured = solver.solve(page, views: all, freedom: .everything)
        let standard = standardSize(near: measured?.page ?? page)

        // Most sheets have a standard size. If one of them explains the views
        // nearly as well as any other size does, it's that one.
        if let standard, standard.mismatch < (measured?.mismatch ?? .infinity) * 1.5 + 0.5 {
            viewsOfSize = views.count
            return standard.page
        }
        guard let measured, measured.mismatch < Limits.mostMismatch else { return nil }
        viewsOfSize = views.count
        return measured.page
    }

    private func standardSize(near page: Page) -> PageSolver.Solution? {
        page.nearbyStandardSizes(tolerance: Limits.sizeError).compactMap { sheet in
            let name = sheet.standardSize?.name ?? ""
            let own = views.compactMap { view in
                view.standardSides[name].map { PageSolver.View(camera: view.camera, sides: $0) }
            }
            // It has to be visible in almost all of them.
            guard Float(own.count) >= 0.75 * Float(views.count) else { return nil }
            return solver.solve(sheet, views: own, freedom: .placeAndDesk)
        }
        .min { $0.mismatch < $1.mismatch }
        .flatMap { $0.mismatch < 2 * Limits.mostMismatch ? $0 : nil }
    }

    private func angle(from a: CameraView, to b: CameraView, at page: Page) -> Float {
        let toA = normalized(a.position - page.pose.center)
        let toB = normalized(b.position - page.pose.center)
        return Float(acos(Double(min(1, max(-1, dot(toA, toB)))))) * 180 / .pi
    }
}
