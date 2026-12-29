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
    var knownPoints: [(id: UInt64, place: Vector)] { pointsByID.map { ($0.key, $0.value.position) } }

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

/// Writes down in a test clip how ARKit discovers the room.
struct RoomNotes {
    private var points = TestClip.PointNotes()
    private var planes: [UUID: TestClip.Plane] = [:]
    private var lastTime = -Double.infinity

    /// - Parameter known: the points from before the clip, for its first look.
    mutating func write(_ frame: ARFrame, known: [(id: UInt64, place: Vector)], at time: Double, into clip: inout TestClip) {
        guard time - lastTime >= TestClip.roomInterval else { return }
        let isFirst = clip.cloud == nil
        lastTime = time

        var seen = isFirst ? known : []
        if let cloud = frame.rawFeaturePoints, !isFirst {
            seen = zip(cloud.identifiers, cloud.points).map { ($0, Vector($1.x, $1.y, $1.z)) }
        }
        clip.cloud = (clip.cloud ?? []) + [points.changes(in: seen, at: time)].compactMap { $0 }

        var changes: [TestClip.Plane] = []
        let anchors = frame.anchors.compactMap { $0 as? ARPlaneAnchor }
        for anchor in anchors {
            var plane = TestClip.Plane(
                time: 0, id: anchor.identifier.uuidString,
                type: ARPlaneAnchor.isClassificationSupported ? anchor.classification.name : nil,
                transform: TestClip.rounded(anchor.transform.numbers),
                boundary: TestClip.rounded(anchor.geometry.boundaryVertices.flatMap { [$0.x, $0.z] })
            )
            if let old = planes[anchor.identifier], old.type == plane.type,
               old.transform == plane.transform, old.boundary == plane.boundary { continue }
            planes[anchor.identifier] = plane
            plane.time = time
            changes.append(plane)
        }
        for id in Set(planes.keys).subtracting(anchors.map(\.identifier)) {
            planes[id] = nil
            changes.append(TestClip.Plane(time: time, id: id.uuidString, removed: true))
        }
        clip.planes = (clip.planes ?? []) + changes
    }
}

private extension ARPlaneAnchor.Classification {
    var name: String {
        switch self {
        case .wall: return "wall"
        case .floor: return "floor"
        case .ceiling: return "ceiling"
        case .table: return "table"
        case .seat: return "seat"
        case .window: return "window"
        case .door: return "door"
        default: return "none"
        }
    }
}
