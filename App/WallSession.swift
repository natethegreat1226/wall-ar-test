import ARKit
import AVFoundation
import RealityKit
import UIKit

/// Runs the AR camera, pins the picture to the wall and measures drift.
///
/// The order of a test is:
/// 1. `placePicture()` pins the picture where the crosshair points.
/// 2. `markSpot()` remembers a real detail on the wall, such as the corner
///    of a light switch, and puts a dot on it.
/// 3. `checkDrift()` is used after walking around. The person aims at the same
///    detail again, and the distance to the dot is the drift.
@MainActor
final class WallSession: ObservableObject {
    /// What the crosshair is pointing at.
    enum Target: String {
        /// ARKit has measured this part of the surface.
        case measured
        /// ARKit is guessing from a few points nearby.
        case guessed
        /// A measured wall, continued past the part ARKit has seen.
        case extended
        case nothing
    }

    @Published private(set) var trackingStatus = "Starting"
    @Published private(set) var target = Target.nothing
    @Published private(set) var isPlaced = false
    @Published private(set) var isSpotMarked = false
    @Published private(set) var lastDrift: Float?
    @Published private(set) var cameraIsBlocked = false
    @Published private(set) var picture = TestPicture.grid

    /// The width of the picture on the wall, in metres.
    @Published var width: Float = 0.6 {
        didSet { updatePictureSize() }
    }
    /// 0 is invisible, 1 is solid.
    @Published var opacity: Float = 0.7 {
        didSet { updatePictureMaterial() }
    }
    /// Lets a hand or a person in front of the wall cover the picture.
    @Published var showsPeopleInFront = false {
        didSet { runCamera() }
    }

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)

    private let mapKeeper = MapKeeper()
    private var report = TestReport()
    private var startTime = Date()
    private var watchTask: Task<Void, Never>?

    private var pictureAnchor: ARAnchor?
    private var anchorEntity: AnchorEntity?
    private var pictureEntity: ModelEntity?
    private var pictureTexture: TextureResource?
    private var markedSpot: PicturePose.Spot?

    // MARK: - Starting and stopping

    func start() {
        guard watchTask == nil else { return }

        arView.session.delegate = mapKeeper
        UIApplication.shared.isIdleTimerDisabled = true
        runCamera()
        watchTask = Task { await watch() }
    }

    /// Forgets the wall and the picture, and begins a new test.
    func startOver() {
        removePicture()
        report = TestReport()
        startTime = Date()
        runCamera(options: [.resetTracking, .removeExistingAnchors])
    }

    private func runCamera(options: ARSession.RunOptions = []) {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.vertical, .horizontal]
        if showsPeopleInFront && Self.canShowPeopleInFront {
            configuration.frameSemantics.insert(.personSegmentationWithDepth)
        }
        arView.session.run(configuration, options: options)
    }

    static let canShowPeopleInFront =
        ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth)

    // MARK: - The picture

    func use(_ newPicture: TestPicture) {
        picture = newPicture
        pictureTexture = nil
        updatePictureSize()
        updatePictureMaterial()
        log("picture changed to \(newPicture.name)")
    }

    /// Pins the picture where the crosshair points, or moves it there.
    func placePicture() {
        guard let hit = surfaceUnderCrosshair(), let camera = cameraPose() else { return }

        let pose = PicturePose(
            surfacePoint: hit.result.worldTransform.position,
            surfaceNormal: hit.result.worldTransform.yAxis,
            cameraPosition: camera.position,
            cameraUp: camera.yAxis
        )
        removePicture()

        let anchor = ARAnchor(name: "picture", transform: simd_float4x4(pose))
        arView.session.add(anchor: anchor)

        let entity = ModelEntity()
        let holder = AnchorEntity(anchor: anchor)
        holder.addChild(entity)
        arView.scene.addAnchor(holder)

        pictureAnchor = anchor
        anchorEntity = holder
        pictureEntity = entity
        updatePictureSize()
        updatePictureMaterial()
        isPlaced = true
        log("picture placed, surface \(hit.target.rawValue), \(centimetres(width)) cm wide")
    }

    private func removePicture() {
        if let pictureAnchor {
            arView.session.remove(anchor: pictureAnchor)
        }
        anchorEntity?.removeFromParent()
        pictureAnchor = nil
        anchorEntity = nil
        pictureEntity = nil
        markedSpot = nil
        isPlaced = false
        isSpotMarked = false
        lastDrift = nil
    }

    private func updatePictureSize() {
        pictureEntity?.model = ModelComponent(
            mesh: .generatePlane(width: width, height: width * picture.shape),
            materials: pictureEntity?.model?.materials ?? []
        )
    }

    private func updatePictureMaterial() {
        guard let pictureEntity else { return }

        if pictureTexture == nil {
            pictureTexture = try? TextureResource.generate(
                from: picture.image,
                options: .init(semantic: .color)
            )
        }
        var material = UnlitMaterial()
        if let pictureTexture {
            material.color = .init(tint: .white, texture: .init(pictureTexture))
        }
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        pictureEntity.model?.materials = [material]
    }

    // MARK: - Measuring drift

    func markSpot() {
        guard let spot = spotUnderCrosshair() else { return }

        anchorEntity?.findEntity(named: "dot")?.removeFromParent()
        let dot = ModelEntity(
            mesh: .generateSphere(radius: 0.002),
            materials: [UnlitMaterial(color: .green)]
        )
        dot.name = "dot"
        dot.position = [spot.right, spot.up, 0]
        anchorEntity?.addChild(dot)

        markedSpot = spot
        isSpotMarked = true
        lastDrift = nil
        log("spot marked")
    }

    func checkDrift() {
        guard let markedSpot, let spot = spotUnderCrosshair() else { return }

        let drift = spot.distance(to: markedSpot)
        lastDrift = drift
        report.addDriftCheck(drift, at: elapsedTime)
    }

    /// Where the crosshair lands on the picture's surface.
    private func spotUnderCrosshair() -> PicturePose.Spot? {
        guard let pose = currentPicturePose(), let ray = arView.ray(through: crosshair) else {
            return nil
        }
        return pose.spot(alongRayFrom: ray.origin, direction: ray.direction)
    }

    // MARK: - Watching the camera

    /// Looks at the AR session ten times a second and notes down once a second.
    private func watch() async {
        var nextSampleTime: TimeInterval = 0

        while !Task.isCancelled {
            updateStatus()
            if elapsedTime < nextSampleTime - 1 {
                nextSampleTime = 0 // The test was started over.
            }
            if elapsedTime >= nextSampleTime {
                addSample()
                nextSampleTime = elapsedTime + 1
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func updateStatus() {
        let permission = AVCaptureDevice.authorizationStatus(for: .video)
        cameraIsBlocked = permission == .denied || permission == .restricted

        let newStatus = arView.session.currentFrame?.camera.trackingState.summary ?? "Starting"
        if newStatus != trackingStatus {
            trackingStatus = newStatus
            log("tracking: \(newStatus)")
        }

        let newTarget = surfaceUnderCrosshair()?.target ?? .nothing
        if newTarget != target {
            target = newTarget
        }
    }

    private func addSample() {
        guard let frame = arView.session.currentFrame else { return }

        let pose = currentPicturePose()
        let cameraPosition = frame.camera.transform.position
        report.add(
            TestReport.Sample(
                time: elapsedTime,
                tracking: trackingStatus,
                surface: target.rawValue,
                featurePoints: frame.rawFeaturePoints?.points.count ?? 0,
                distance: pose.map { length(cameraPosition - $0.center) },
                angle: pose?.viewingAngle(from: cameraPosition),
                correction: pose.flatMap(correction)
            )
        )
    }

    /// How far ARKit has moved the picture since it was placed.
    private func correction(of pose: PicturePose) -> Float? {
        pictureAnchor.map { length(pose.center - $0.transform.position) }
    }

    // MARK: - Reading the AR session

    private var crosshair: CGPoint {
        CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
    }

    private func surfaceUnderCrosshair() -> (result: ARRaycastResult, target: Target)? {
        guard !arView.bounds.isEmpty else { return nil }

        // Best first: a surface ARKit has measured, then its quick guess, then
        // the endless version of a wall it has only seen part of.
        let attempts: [(ARRaycastQuery.Target, ARRaycastQuery.TargetAlignment, Target)] = [
            (.existingPlaneGeometry, .any, .measured),
            (.estimatedPlane, .vertical, .guessed),
            (.existingPlaneInfinite, .vertical, .extended),
        ]
        for (allowing, alignment, target) in attempts {
            let results = arView.raycast(from: crosshair, allowing: allowing, alignment: alignment)
            if let result = results.first {
                return (result, target)
            }
        }
        return nil
    }

    /// The camera's place in the room, turned to match an upright phone.
    private func cameraPose() -> simd_float4x4? {
        arView.session.currentFrame?.camera.viewMatrix(for: .portrait).inverse
    }

    /// Where ARKit thinks the picture is now. It can differ from where the
    /// picture was placed, because ARKit keeps improving its map of the room.
    private func currentPicturePose() -> PicturePose? {
        guard let pictureAnchor else { return nil }

        let anchors = arView.session.currentFrame?.anchors ?? []
        let current = anchors.first { $0.identifier == pictureAnchor.identifier }
        return current.map { PicturePose($0.transform) }
    }

    // MARK: - The report

    func reportText() -> String {
        let phone = "\(UIDevice.modelIdentifier), iOS \(UIDevice.current.systemVersion)"
        let size = "\(centimetres(width)) x \(centimetres(width * picture.shape)) cm"
        let people = showsPeopleInFront ? "on" : "off"
        return report.text(
            device: phone,
            picture: "\(picture.name), \(size), hand in front \(people)"
        )
    }

    private var elapsedTime: TimeInterval {
        Date().timeIntervalSince(startTime)
    }

    private func log(_ text: String) {
        report.addEvent(text, at: elapsedTime)
    }

    private func centimetres(_ metres: Float) -> String {
        String(format: "%.0f", metres * 100)
    }
}

/// Tells ARKit to look for the same wall again after a pause, such as a phone
/// call, instead of beginning a new map.
private final class MapKeeper: NSObject, ARSessionDelegate {
    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool {
        true
    }
}

// MARK: - Small helpers

private extension ARCamera.TrackingState {
    var summary: String {
        switch self {
        case .normal: return "Good"
        case .notAvailable: return "Starting"
        case .limited(.initializing): return "Move the phone slowly"
        case .limited(.excessiveMotion): return "Moving too fast"
        case .limited(.insufficientFeatures): return "Too few details"
        case .limited(.relocalizing): return "Finding the wall again"
        case .limited: return "Limited"
        }
    }
}

private extension simd_float4x4 {
    var xAxis: Vector { Vector(columns.0.x, columns.0.y, columns.0.z) }
    var yAxis: Vector { Vector(columns.1.x, columns.1.y, columns.1.z) }
    var zAxis: Vector { Vector(columns.2.x, columns.2.y, columns.2.z) }
    var position: Vector { Vector(columns.3.x, columns.3.y, columns.3.z) }

    init(_ pose: PicturePose) {
        self.init(
            SIMD4(pose.right, 0),
            SIMD4(pose.up, 0),
            SIMD4(pose.normal, 0),
            SIMD4(pose.center, 1)
        )
    }
}

private extension PicturePose {
    init(_ transform: simd_float4x4) {
        self.init(
            center: transform.position,
            right: transform.xAxis,
            up: transform.yAxis,
            normal: transform.zAxis
        )
    }
}

private extension UIDevice {
    /// Apple's internal name, such as "iPhone17,3" for an iPhone 16.
    static var modelIdentifier: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
