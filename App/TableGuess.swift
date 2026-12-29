import Foundation

/// Works out where the table is from the sheet of paper that lies on it.
///
/// In dim light ARKit can take half a minute to recognize a table. The paper's
/// corners say the same thing much sooner. A table is level, so only its height
/// is missing, and there are two ways to know that:
/// - From two places, the corners only fit together at the right height.
/// - A phone on a stand sees one place only. Then a sheet with the shape of
///   Letter or A4 also has that size, which tells how far away it is.
struct TableGuess {
    /// Sheets that were seen in one picture. The corners go around each sheet.
    private struct Look {
        var sheets: [[Pixel]]
        var camera: CameraView
        var time: Double
    }

    private var looks: [Look] = []

    private enum Limits {
        /// How far below the phone a table can be, in metres.
        static let nearest: Float = 0.12
        static let furthest: Float = 1.3
        /// Two places have to be this far apart, compared with the distance.
        static let shareOfDistance: Float = 0.12
        /// How far the corners may miss each other, in pixels.
        static let miss: Float = 14
        /// A phone that doesn't move gets a guess after so many seconds.
        static let patience = 1.5
        /// How far a standard sheet's shape and size may be off.
        static let shape: Float = 0.05
        static let size: Float = 0.08
        static let mostLooks = 12
        /// Seconds after which a look is too old, because the sheet may have moved.
        static let longest = 8.0
    }

    /// Returns the table under one of these sheets, or nil if it takes another look.
    mutating func table(under sheets: [[Pixel]], camera: CameraView, time: Double) -> PicturePose? {
        looks.removeAll { time - $0.time > Limits.longest }
        defer { remember(Look(sheets: sheets, camera: camera, time: time)) }

        for sheet in sheets {
            if let depth = depthFromTwoPlaces(sheet, camera), let page = page(sheet, camera, depth) {
                // A standard size is more exact than the crossing of two views.
                let exact = standardDepths(of: page, at: depth)
                    .filter { abs($0 / depth - 1) < Limits.size }
                    .min { abs($0 - depth) < abs($1 - depth) }
                return level(exact ?? depth, below: camera)
            }
        }
        guard let first = looks.first, time - first.time >= Limits.patience,
              looks.allSatisfy({ length($0.camera.position - camera.position) < 0.03 })
        else { return nil }
        for sheet in sheets {
            // A5 and A3 have the same shape as A4, which is far more common.
            if let page = page(sheet, camera, 0.5), let depth = standardDepths(of: page, at: 0.5).first {
                return level(depth, below: camera)
            }
        }
        return nil
    }

    /// Keeps looks from places that differ. They are the ones that tell the height.
    private mutating func remember(_ look: Look) {
        guard !look.sheets.isEmpty else { return }
        if let last = looks.last, length(last.camera.position - look.camera.position) < 0.01,
           looks.count > 1 { return }
        looks.append(look)
        if looks.count > Limits.mostLooks { looks.remove(at: 1) }
    }

    private func level(_ depth: Float, below camera: CameraView) -> PicturePose {
        let place = camera.position - Vector(0, depth, 0)
        // The app is used upright, so the picture's left is the top of the screen.
        return PicturePose(
            surfacePoint: place, surfaceNormal: Vector(0, 1, 0),
            cameraPosition: camera.position, cameraUp: -camera.right
        )
    }

    private func page(_ sheet: [Pixel], _ camera: CameraView, _ depth: Float) -> Page? {
        Page(cornerPixels: sheet, camera: camera, surface: level(depth, below: camera))
    }

    /// How far down the table is if this sheet has a standard size.
    private func standardDepths(of page: Page, at depth: Float) -> [Float] {
        let (short, long) = (min(page.width, page.height), max(page.width, page.height))
        return Page.StandardSize.all
            .filter { abs((long / short) / ($0.long / $0.short) - 1) < Limits.shape }
            .sorted { a, b in
                func difference(_ size: Page.StandardSize) -> Float { abs((long / short) / (size.long / size.short) - 1) }
                // A4, A5 and A3 only differ by rounding, so the order in the list decides.
                return difference(a) < difference(b) - 0.01
            }
            .map { depth * ($0.short / short + $0.long / long) / 2 }
            .filter { $0 > Limits.nearest && $0 < Limits.furthest }
    }

    /// The height at which this sheet lies in the same place as in an earlier look.
    private func depthFromTwoPlaces(_ sheet: [Pixel], _ camera: CameraView) -> Float? {
        let further = looks.sorted {
            length($0.camera.position - camera.position) > length($1.camera.position - camera.position)
        }
        for look in further.prefix(3) {
            let distance = length(look.camera.position - camera.position)
            guard distance > Limits.nearest * Limits.shareOfDistance else { return nil }
            for other in look.sheets {
                var best: (depth: Float, miss: Float)?
                var depth = Limits.nearest
                while depth < Limits.furthest {
                    let miss = miss(of: sheet, camera, from: other, look.camera, depth)
                    if miss < best?.miss ?? .infinity { best = (depth, miss) }
                    depth *= 1.01
                }
                if let best, best.miss < Limits.miss, distance > best.depth * Limits.shareOfDistance,
                   best.depth > Limits.nearest * 1.05, best.depth < Limits.furthest * 0.95 {
                    return best.depth
                }
            }
        }
        return nil
    }

    /// How far the corners are apart in the other picture, in pixels.
    private func miss(
        of sheet: [Pixel], _ camera: CameraView, from other: [Pixel], _ otherCamera: CameraView, _ depth: Float
    ) -> Float {
        let table = level(depth, below: camera)
        let corners = sheet.compactMap { pixel -> Pixel? in
            table.spot(alongRayFrom: camera.position, direction: camera.direction(through: pixel))
                .flatMap { otherCamera.pixel(of: table.center + table.right * $0.right + table.up * $0.up) }
        }
        guard corners.count == 4, other.count == 4 else { return .infinity }
        // The corners can start anywhere.
        return (0..<4).map { turn in
            (0..<4).map { corner -> Float in
                let d = corners[(corner + turn) % 4] - other[corner]
                return (d * d).sum().squareRoot()
            }.max()!
        }.min()!
    }
}
