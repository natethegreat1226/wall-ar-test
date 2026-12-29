import Foundation

/// Lays a page exactly on the edges in one camera picture. It has no memory:
/// PageTracker decides what to believe.
struct PageFitter {
    /// A place for the page, and how much of its edges can be seen there.
    struct Sighting {
        var page: Page
        var sides: [EdgeFinder.Side]
        /// The typical distance between the page and the edges, in pixels.
        var mismatch: Float

        /// The edge points that agree, of 160.
        var points: Int { sides.map(\.points.count).reduce(0, +) }
        /// The share of the edge inside the picture that shows.
        var share: Float { Float(points) / Float(max(1, sides.map(\.placesInView).reduce(0, +))) }
        var clearSides: Int { sides.filter(\.isClear).count }
        /// All around the page there is an edge where one should be. A sheet of
        /// another size has its edge somewhere else on one side.
        var showsAllSides: Bool { sides.count == 4 && sides.allSatisfy(\.isGood) && clearSides >= 3 }
    }

    static let firstSearch: Float = 0.025
    static let search: Float = 0.012
    private let mostMismatch: Float = 4
    /// How far off the first guess of a size can be, as a share.
    private let firstSizeError: Float = 0.1

    /// How far off the width may be to look for a longer sheet, and how much of
    /// that sheet's length can be missing.
    private let widthError: Float = 0.04
    private let mostMissing: Float = 0.3

    var finder = EdgeFinder()
    private let solver = PageSolver()

    /// Fits a page to the edges. At least three sides must show.
    func fit(
        _ rough: Page, image: GrayImage, camera: CameraView, freedom: PageSolver.Freedom
    ) -> Page? {
        var result = rough
        for searchDistance in [Self.firstSearch, Self.search, Self.search / 2] {
            let found = finder.findSides(
                of: result, in: image, camera: camera, searchDistance: searchDistance
            )
            guard found.filter(\.isGood).count >= 3 else { return nil }

            let view = PageSolver.View(camera: camera, sides: found)
            guard let solution = solver.solve(result, views: [view], freedom: freedom),
                  solution.mismatch < mostMismatch
            else { return nil }
            result = solution.page
        }
        return result
    }

    /// Looks for the known sheet on the whole table.
    func search(for page: Page, contrast: Float? = nil, image: GrayImage, camera: CameraView) -> Sighting? {
        let found = PageSearch(contrast: contrast).findPlaces(for: page, in: image, camera: camera)
            .compactMap { sighting(of: $0, image: image, camera: camera, freedom: .place) }
        guard let best = found.max(by: { $0.points < $1.points }) else { return nil }
        // Of two sheets that show about as well, the nearer one is more likely ours.
        return found
            .filter { $0.share >= best.share - 0.1 && $0.points * 3 >= best.points * 2 }
            .min { length($0.page.pose.center - page.pose.center) < length($1.page.pose.center - page.pose.center) }
    }

    /// The page as each standard size that is about as large. Knowing the size,
    /// one picture also tells how high the paper lies, which ARKit only knows
    /// to about a centimetre.
    func standardSheets(near rough: Page, image: GrayImage, camera: CameraView) -> [Sighting] {
        rough.nearbyStandardSizes(tolerance: firstSizeError).compactMap {
            sighting(of: $0, image: image, camera: camera, freedom: .placeAndHeight)
        }
    }

    /// The standard sizes that are as wide as the rough page, but longer.
    /// Tape over the corners, or a line printed across the sheet, can make the
    /// page look too short. Then the rest of it is at one of the two ends.
    func longerSheets(than rough: Page, image: GrayImage, camera: CameraView) -> [Sighting] {
        rough.longerStandardSizes(tolerance: widthError, mostMissing: mostMissing).compactMap {
            sighting(of: $0, image: image, camera: camera, freedom: .placeAndHeight)
        }
    }

    func sighting(
        of rough: Page, image: GrayImage, camera: CameraView, freedom: PageSolver.Freedom
    ) -> Sighting? {
        guard let page = fit(rough, image: image, camera: camera, freedom: freedom) else { return nil }
        let sides = finder.findSides(
            of: page, in: image, camera: camera, searchDistance: Self.search / 2
        )
        guard let solution = solver.solve(
            page, views: [.init(camera: camera, sides: sides)], freedom: freedom
        ) else { return nil }
        return Sighting(page: solution.page, sides: sides, mismatch: solution.mismatch)
    }
}
