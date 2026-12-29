/// The maths for placing a flat picture on a surface.
///
/// This file uses plain Swift only (no ARKit), so it can be tested on any
/// computer. All distances are in metres.

import Foundation

typealias Vector = SIMD3<Float>

func dot(_ a: Vector, _ b: Vector) -> Float {
    (a * b).sum()
}

func cross(_ a: Vector, _ b: Vector) -> Vector {
    Vector(
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    )
}

func length(_ a: Vector) -> Float {
    dot(a, a).squareRoot()
}

func normalized(_ a: Vector) -> Vector {
    a / length(a)
}

/// Where a picture sits in the room and which way it faces.
struct PicturePose {
    var center: Vector
    /// Points to the picture's right edge.
    var right: Vector
    /// Points to the picture's top edge.
    var up: Vector
    /// Points out of the surface, towards the viewer.
    var normal: Vector

    /// A spot on the picture, measured from its centre.
    struct Spot {
        var right: Float
        var up: Float

        func distance(to other: Spot) -> Float {
            let sideways = right - other.right
            let upwards = up - other.up
            return (sideways * sideways + upwards * upwards).squareRoot()
        }
    }
}

extension PicturePose {
    /// A direction seen from another pose, turned along with it to this one.
    func direction(_ direction: Vector, from old: PicturePose) -> Vector {
        right * dot(direction, old.right) + up * dot(direction, old.up)
            + normal * dot(direction, old.normal)
    }

    /// This pose after something it's fixed to was moved.
    func carried(from old: PicturePose, to new: PicturePose) -> PicturePose {
        PicturePose(
            center: new.center + new.direction(center - old.center, from: old),
            right: new.direction(right, from: old),
            up: new.direction(up, from: old),
            normal: new.direction(normal, from: old)
        ).straightened
    }

    /// This pose on another plane, in the place where the viewer sees its middle now.
    func laid(onto point: Vector, normal newNormal: Vector, seenFrom viewer: Vector) -> PicturePose {
        var result = self
        let direction = center - viewer
        let approach = dot(direction, newNormal)
        if abs(approach) > 0.0001 {
            result.center = viewer + direction * (dot(point - viewer, newNormal) / approach)
        }
        let normal = normalized(newNormal)
        result.normal = normal
        result.up = normalized(up - normal * dot(up, normal))
        result.right = cross(result.up, normal)
        return result
    }

    /// The same pose with its three directions exactly at right angles and of
    /// length 1. Every calculation is off by a tiny bit, and that would add up
    /// until the picture is stretched.
    var straightened: PicturePose {
        var result = self
        result.up = normalized(up)
        result.normal = normalized(normal - result.up * dot(normal, result.up))
        result.right = cross(result.up, result.normal)
        return result
    }
}

extension PicturePose {
    /// Works out how a picture should sit on a surface.
    ///
    /// On a wall the picture stands upright, using gravity. On a floor or a
    /// table there is no "upright", so its top points away from the viewer.
    init(
        surfacePoint: Vector,
        surfaceNormal: Vector,
        cameraPosition: Vector,
        cameraUp: Vector
    ) {
        var normal = normalized(surfaceNormal)
        let pointsAwayFromViewer = dot(normal, cameraPosition - surfacePoint) < 0
        if pointsAwayFromViewer {
            normal = -normal
        }

        let gravityUp = Vector(0, 1, 0)
        let surfaceIsLevel = abs(normal.y) > 0.85
        let wantedUp = surfaceIsLevel ? cameraUp : gravityUp

        // Remove the part of "up" that sticks out of the surface.
        let up = normalized(wantedUp - normal * dot(wantedUp, normal))

        self.init(
            center: surfacePoint,
            right: cross(up, normal),
            up: up,
            normal: normal
        )
    }

    /// Finds the spot on the picture's surface that a line of sight hits.
    /// Returns nil when the line runs along the surface or points away from it.
    func spot(alongRayFrom origin: Vector, direction: Vector) -> Spot? {
        let approach = dot(direction, normal)
        guard abs(approach) > 0.0001 else { return nil }

        let distance = dot(center - origin, normal) / approach
        guard distance > 0 else { return nil }

        let fromCenter = origin + direction * distance - center
        return Spot(right: dot(fromCenter, right), up: dot(fromCenter, up))
    }

    /// How far the viewer has moved to the side, in degrees.
    /// 0 is straight in front of the picture, 90 is along the wall.
    func viewingAngle(from cameraPosition: Vector) -> Float {
        let towardsCamera = normalized(cameraPosition - center)
        let cosine = min(1, max(-1, dot(towardsCamera, normal)))
        return acosDegrees(cosine)
    }
}

private func acosDegrees(_ cosine: Float) -> Float {
    Float(acos(Double(cosine)) * 180 / .pi)
}
