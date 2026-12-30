import Foundation

/// A sheet of paper in the room.
struct Page {
    var pose: PicturePose
    /// In metres.
    var width: Float
    var height: Float

    /// Top left, top right, bottom right, bottom left.
    var corners: [Vector] {
        let toRight = pose.right * (width / 2)
        let toTop = pose.up * (height / 2)
        return [
            pose.center - toRight + toTop,
            pose.center + toRight + toTop,
            pose.center + toRight - toTop,
            pose.center - toRight - toTop,
        ]
    }

    /// The largest distance any corner moved between two versions of a page.
    func largestCornerDistance(to other: Page) -> Float {
        zip(corners, other.corners).map { length($0 - $1) }.max() ?? 0
    }

    /// The same sheet turned by 90 degrees, to whichever side comes closer to
    /// the given direction.
    func turnedQuarter(towards direction: Vector) -> Page {
        var result = self
        result.pose.up = dot(pose.right, direction) >= 0 ? pose.right : -pose.right
        result.pose.right = cross(result.pose.up, pose.normal)
        result.width = height
        result.height = width
        return result
    }

    /// The same sheet, turned by half if that brings its top closer to the given
    /// direction. Its outline looks the same both ways, so the smaller turn counts.
    func upright(like direction: Vector) -> Page {
        guard dot(pose.up, direction) < 0 else { return self }
        var result = self
        result.pose.up = -pose.up
        result.pose.right = -pose.right
        return result
    }

    /// "Letter", "A4" and so on, if the size is close enough to one.
    var standardSize: StandardSize? {
        StandardSize.all.first { $0.matches(width: width, height: height) }
    }

    /// This page with each standard size that is about as large.
    func nearbyStandardSizes(tolerance: Float) -> [Page] {
        StandardSize.all
            .filter { $0.matches(width: width, height: height, tolerance: tolerance) }
            .map { size in
                var result = self
                result.width = width < height ? size.short : size.long
                result.height = width < height ? size.long : size.short
                return result
            }
    }

    /// This page made longer to each standard size that has the same width, once
    /// at the one end and once at the other.
    func longerStandardSizes(tolerance: Float, mostMissing: Float) -> [Page] {
        StandardSize.all.flatMap { size in
            [(size.short, size.long), (size.long, size.short)].flatMap { newWidth, newHeight -> [Page] in
                func isSame(_ old: Float, _ new: Float) -> Bool { abs(old / new - 1) < tolerance }
                func isShorter(_ old: Float, _ new: Float) -> Bool {
                    old < new * (1 - tolerance) && old > new * (1 - mostMissing)
                }
                let direction: Vector
                if isSame(width, newWidth), isShorter(height, newHeight) {
                    direction = pose.up * ((newHeight - height) / 2)
                } else if isSame(height, newHeight), isShorter(width, newWidth) {
                    direction = pose.right * ((newWidth - width) / 2)
                } else {
                    return []
                }
                return [direction, -direction].map {
                    var result = self
                    result.width = newWidth
                    result.height = newHeight
                    result.pose.center += $0
                    return result
                }
            }
        }
    }

    struct StandardSize {
        var name: String
        var short: Float
        var long: Float

        static let all = [
            StandardSize(name: "Letter", short: 0.2159, long: 0.2794),
            StandardSize(name: "A4", short: 0.210, long: 0.297),
            StandardSize(name: "A5", short: 0.148, long: 0.210),
            StandardSize(name: "A3", short: 0.297, long: 0.420),
            StandardSize(name: "Legal", short: 0.2159, long: 0.3556),
            StandardSize(name: "Tabloid", short: 0.2794, long: 0.4318),
        ]

        func matches(width: Float, height: Float, tolerance: Float = 0.012) -> Bool {
            return abs(min(width, height) / short - 1) < tolerance
                && abs(max(width, height) / long - 1) < tolerance
        }
    }
}

extension Page {
    /// Makes a page from four corners seen in a camera picture, by laying them
    /// on a flat surface. The corners must go around the page in order.
    ///
    /// Returns nil when the corners can't be a sheet of paper.
    init?(cornerPixels: [Pixel], camera: CameraView, surface: PicturePose) {
        guard cornerPixels.count == 4 else { return nil }

        var corners: [Vector] = []
        for pixel in cornerPixels {
            let direction = camera.direction(through: pixel)
            guard let spot = surface.spot(alongRayFrom: camera.position, direction: direction) else {
                return nil
            }
            corners.append(surface.center + surface.right * spot.right + surface.up * spot.up)
        }

        // Make the order clockwise as seen by the viewer.
        let turn = cross(corners[1] - corners[0], corners[2] - corners[1])
        if dot(turn, surface.normal) > 0 {
            corners.reverse()
        }

        // The top is the side that lies furthest in the surface's "up" direction.
        let middle = corners.reduce(Vector.zero, +) / 4
        let top = (0..<4).max { first, second in
            func height(_ side: Int) -> Float {
                dot((corners[side] + corners[(side + 1) % 4]) / 2 - middle, surface.up)
                    / max(0.001, length((corners[side] + corners[(side + 1) % 4]) / 2 - middle))
            }
            return height(first) < height(second)
        }!
        corners = (0..<4).map { corners[($0 + top) % 4] }

        let topSide = corners[1] - corners[0]
        let bottomSide = corners[2] - corners[3]
        let leftSide = corners[0] - corners[3]
        let rightSide = corners[1] - corners[2]
        guard Self.areSimilar(topSide, bottomSide), Self.areSimilar(leftSide, rightSide) else {
            return nil
        }

        let up = normalized(leftSide + rightSide)
        self.init(
            pose: PicturePose(
                center: middle,
                right: cross(up, surface.normal),
                up: up,
                normal: surface.normal
            ),
            width: (length(topSide) + length(bottomSide)) / 2,
            height: (length(leftSide) + length(rightSide)) / 2
        )
        let possibleSizes: ClosedRange<Float> = 0.05...1.5
        guard possibleSizes.contains(width), possibleSizes.contains(height) else { return nil }
    }

    /// Opposite sides of a sheet have about the same length.
    private static func areSimilar(_ a: Vector, _ b: Vector) -> Bool {
        let shorter = min(length(a), length(b))
        let longer = max(length(a), length(b))
        return shorter > 0.75 * longer
    }
}
