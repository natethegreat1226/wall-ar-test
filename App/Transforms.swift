import ARKit

// Small bridges between ARKit's matrices and this app's own types.

extension simd_float4x4 {
    var xAxis: Vector { Vector(columns.0.x, columns.0.y, columns.0.z) }
    var yAxis: Vector { Vector(columns.1.x, columns.1.y, columns.1.z) }
    var zAxis: Vector { Vector(columns.2.x, columns.2.y, columns.2.z) }
    var position: Vector { Vector(columns.3.x, columns.3.y, columns.3.z) }

    /// All 16 numbers, column by column.
    var numbers: [Float] {
        [columns.0, columns.1, columns.2, columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }

    init(_ pose: PicturePose) {
        self.init(
            SIMD4(pose.right, 0),
            SIMD4(pose.up, 0),
            SIMD4(pose.normal, 0),
            SIMD4(pose.center, 1)
        )
    }
}

extension PicturePose {
    init(_ transform: simd_float4x4) {
        self.init(
            center: transform.position,
            right: transform.xAxis,
            up: transform.yAxis,
            normal: transform.zAxis
        )
    }
}

extension CameraView {
    /// - Parameter origin: the place that all positions are measured from.
    init(_ camera: ARCamera, relativeTo origin: simd_float4x4 = matrix_identity_float4x4) {
        let transform = origin.inverse * camera.transform
        let lens = camera.intrinsics
        self.init(
            position: transform.position,
            right: transform.xAxis,
            down: -transform.yAxis,
            forward: -transform.zAxis,
            focalLength: Pixel(lens.columns.0.x, lens.columns.1.y),
            opticalCenter: Pixel(lens.columns.2.x, lens.columns.2.y)
        )
    }
}

extension ARCamera.TrackingState {
    var summary: String {
        switch self {
        case .normal: return "Good"
        case .notAvailable: return "Starting"
        case .limited(.initializing): return "Move the phone slowly"
        case .limited(.excessiveMotion): return "Moving too fast"
        case .limited(.insufficientFeatures): return "Too few details"
        case .limited(.relocalizing): return "Finding the place again"
        case .limited: return "Limited"
        }
    }
}
