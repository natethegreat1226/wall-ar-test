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

    private let finder = EdgeFinder()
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
    func search(for page: Page, image: GrayImage, camera: CameraView) -> Sighting? {
        PageSearch().findPlaces(for: page, in: image, camera: camera)
            .compactMap { sighting(of: $0, image: image, camera: camera, freedom: .place) }
            .max { $0.points < $1.points }
    }

    /// The page as each standard size that is about as large. Knowing the size,
    /// one picture also tells how high the paper lies, which ARKit only knows
    /// to about a centimetre.
    func standardSheets(near rough: Page, image: GrayImage, camera: CameraView) -> [Sighting] {
        rough.nearbyStandardSizes(tolerance: firstSizeError).compactMap {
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
