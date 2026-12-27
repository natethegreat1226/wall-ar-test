import ARKit

/// Collects what ARKit sees over time: the points it has found in the room and
/// the path of the phone. The developer view draws it as a small 3D map.
struct RoomMap {
    private struct Point {
        var position: Vector
        var lastSeen: TimeInterval
    }

    private var pointsByID: [UInt64: Point] = [:]
    private(set) var path: [Vector] = []

    private let mostPoints = 3000
    private let longestPath = 600

    var points: [Vector] { pointsByID.values.map(\.position) }

    mutating func add(_ cloud: ARPointCloud?, camera: Vector, at time: TimeInterval) {
        if let cloud {
            for (id, position) in zip(cloud.identifiers, cloud.points) {
                pointsByID[id] = Point(position: position, lastSeen: time)
            }
        }
        if pointsByID.count > mostPoints {
            // Forget the oldest third.
            let oldest = pointsByID.sorted { $0.value.lastSeen < $1.value.lastSeen }
            for (id, _) in oldest.prefix(mostPoints / 3) {
                pointsByID[id] = nil
            }
        }

        let hasMoved = path.last.map { length($0 - camera) > 0.01 } ?? true
        if hasMoved {
            path.append(camera)
            path = Array(path.suffix(longestPath))
        }
    }
}
