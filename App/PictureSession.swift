import ARKit
import AVFoundation
import RealityKit
import UIKit

/// Runs the AR camera and keeps the picture in place, on a wall or on paper.
///
/// Everything in the scene hangs together like this:
///
///     ARKit anchor     a fixed place in the room, kept by ARKit
///     └ board          the wall spot or the sheet of paper
///       ├ picture
///       ├ green dot    from "Mark spot"
///       └ edge marks   developer view
///
/// On a wall the board never moves. On paper, PageWorker finds the sheet and
/// the board follows it when the paper is moved.
@MainActor
final class PictureSession: ObservableObject {
    enum Mode: String, CaseIterable {
        case wall = "Wall"
        case paper = "Paper"
    }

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

    // What the screen shows.
    @Published private(set) var trackingStatus = "Starting"
    @Published private(set) var target = Target.nothing
    @Published private(set) var isPlaced = false
    @Published private(set) var isFindingPage = false
    @Published private(set) var pageLook = PageWorker.Output()
    @Published private(set) var isSpotMarked = false
    @Published private(set) var lastDrift: Float?
    @Published private(set) var cameraIsBlocked = false
    @Published private(set) var picture = TestPicture.grid
    @Published private(set) var details = DeveloperDetails()

    // What the person can change.
    @Published var mode = Mode.wall {
        didSet { if mode != oldValue { changeMode() } }
    }
    /// The picture's width on a wall, in metres.
    @Published var wallWidth: Float = 0.6 {
        didSet { updatePicture() }
    }
    /// How much of the paper the picture fills. 1 is all of it.
    @Published var paperFill: Float = 1 {
        didSet { updatePicture() }
    }
    /// 0 is invisible, 1 is solid.
    @Published var opacity: Float = 0.7 {
        didSet { updatePicture() }
    }
    @Published var isTurned = false {
        didSet { updatePicture() }
    }
    /// Lets a hand or a person in front of the picture cover it.
    @Published var showsPeopleInFront = false {
        didSet { runCamera() }
    }
    @Published var showsDeveloperView = false {
        didSet { updateDeveloperMarks() }
    }

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)

    private let mapKeeper = MapKeeper()
    private let pageWorker = PageWorker()
    private var pageWorkerIsBusy = false
    /// Goes up when the scene is cleared, so that late answers are ignored.
    private var sceneNumber = 0

    private var anchor: ARAnchor?
    private var anchorEntity: AnchorEntity?
    private let board = Entity()
    private let pictureEntity = PictureEntity()
    private let edgeMarks = EdgeMarks()
    private var spotEntity: ModelEntity?
    private var markedSpot: PicturePose.Spot?

    private var report = TestReport()
    private var roomMap = RoomMap()
    private var startTime = Date()
    private var watchTask: Task<Void, Never>?

    static let canShowPeopleInFront =
        ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth)

    // MARK: - Starting and stopping

    func start() {
        guard watchTask == nil else { return }

        board.addChild(pictureEntity.entity)
        board.addChild(edgeMarks.entity)
        arView.session.delegate = mapKeeper
        UIApplication.shared.isIdleTimerDisabled = true
        runCamera()
        watchTask = Task { await watch() }
    }

    /// Forgets the room and the picture, and begins a new test.
    func startOver() {
        clearScene()
        report = TestReport()
        roomMap = RoomMap()
        startTime = Date()
        runCamera(options: [.resetTracking, .removeExistingAnchors])
        log("started, \(mode.rawValue.lowercased()) mode")
    }

    private func changeMode() {
        clearScene()
        log("changed to \(mode.rawValue.lowercased()) mode")
    }

    private func runCamera(options: ARSession.RunOptions = []) {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.vertical, .horizontal]
        if showsPeopleInFront && Self.canShowPeopleInFront {
            configuration.frameSemantics.insert(.personSegmentationWithDepth)
        }
        arView.session.run(configuration, options: options)
    }

    // MARK: - Placing the picture

    /// Pins the picture to the wall where the crosshair points, or moves it there.
    func placeOnWall() {
        guard let surface = surfaceUnderCrosshair() else { return }

        clearScene()
        addAnchor(at: surface.pose)
        updatePicture()
        log("picture placed, surface \(surface.target.rawValue), \(centimetres(wallWidth)) cm wide")
    }

    /// Looks for a sheet of paper until it's found.
    func findPage() {
        clearScene()
        isFindingPage = true
        log("looking for the page")
    }

    func stopFindingPage() {
        clearScene()
        log("stopped looking")
    }

    func use(_ newPicture: TestPicture) {
        picture = newPicture
        updatePicture()
        log("picture changed to \(newPicture.name)")
    }

    private func addAnchor(at pose: PicturePose) {
        let newAnchor = ARAnchor(name: "picture", transform: simd_float4x4(pose))
        arView.session.add(anchor: newAnchor)

        let holder = AnchorEntity(anchor: newAnchor)
        board.transform = .identity
        holder.addChild(board)
        arView.scene.addAnchor(holder)

        anchor = newAnchor
        anchorEntity = holder
        isPlaced = true
    }

    private func clearScene() {
        if let anchor {
            arView.session.remove(anchor: anchor)
        }
        anchorEntity?.removeFromParent()
        board.removeFromParent()
        spotEntity?.removeFromParent()
        anchor = nil
        anchorEntity = nil
        spotEntity = nil
        markedSpot = nil

        isPlaced = false
        isFindingPage = false
        isSpotMarked = false
        lastDrift = nil
        pageLook = PageWorker.Output()
        updateDeveloperMarks()

        sceneNumber += 1
        Task { await pageWorker.reset() }
    }

    private func updatePicture() {
        let size = pictureSize
        // A turned picture is drawn with its own width, then rotated.
        pictureEntity.update(
            picture: picture,
            width: isTurned ? size.height : size.width,
            height: isTurned ? size.width : size.height,
            opacity: opacity
        )
        pictureEntity.entity.orientation = simd_quatf(angle: isTurned ? .pi / 2 : 0, axis: [0, 0, 1])
    }

    /// The space the picture takes on the wall or the paper, in metres.
    private var pictureSize: (width: Float, height: Float) {
        let shape = isTurned ? 1 / picture.shape : picture.shape
        guard mode == .paper, let page = pageLook.page else {
            return (wallWidth, wallWidth * shape)
        }
        let width = min(page.width, page.height / shape) * paperFill
        return (width, width * shape)
    }

    // MARK: - Following the paper

    private func lookForPage(_ frame: ARFrame) {
        guard isFindingPage || pageLook.page != nil, !pageWorkerIsBusy else { return }

        // Until the page has an anchor, places are measured from the room's origin.
        let origin = currentAnchorTransform()
        guard anchor == nil || origin != nil else { return }

        let input = PageWorker.Input(
            picture: frame.capturedImage,
            camera: CameraView(frame.camera, relativeTo: origin ?? matrix_identity_float4x4),
            surface: origin == nil ? surfaceUnderCrosshair()?.pose : nil
        )
        let number = sceneNumber
        pageWorkerIsBusy = true
        Task {
            let output = await pageWorker.look(input)
            if number == sceneNumber {
                await use(output)
            }
            pageWorkerIsBusy = false
        }
    }

    private func use(_ look: PageWorker.Output) async {
        guard let page = look.page else {
            pageLook = look
            return
        }

        if anchor == nil {
            let number = sceneNumber
            addAnchor(at: page.pose)
            await pageWorker.makePageTheOrigin()
            guard number == sceneNumber else { return } // Cleared in the meantime.
            isFindingPage = false
            pageLook = look
            updatePicture()
            log("page found, \(pageSizeText(page)), \(Int(look.milliseconds)) ms")
            return
        }

        let old = pageLook
        pageLook = look
        board.transform = Transform(matrix: simd_float4x4(page.pose))
        edgeMarks.update(page: page, sides: look.sides)

        if old.page?.width != page.width || old.page?.height != page.height {
            updatePicture()
        }
        if look.isMeasured && !old.isMeasured {
            log("page measured from \(look.viewCount) views, \(pageSizeText(page))")
        }
        if let oldPage = old.page, old.shift > 0, page.largestCornerDistance(to: oldPage) > 0.005 {
            log("page moved \(centimetres(page.largestCornerDistance(to: oldPage), digits: 1)) cm")
        }
        if look.status != old.status, old.status != .searching {
            log("page: \(look.status.rawValue)")
        }
    }

    func pageSizeText(_ page: Page) -> String {
        let size = "\(centimetres(page.width, digits: 1)) x \(centimetres(page.height, digits: 1)) cm"
        return page.standardSize.map { "\(size) (\($0.name))" } ?? size
    }

    // MARK: - Measuring drift

    /// Remembers a real detail under the crosshair and puts a green dot on it.
    func markSpot() {
        guard let spot = spotUnderCrosshair() else { return }

        spotEntity?.removeFromParent()
        let dot = ModelEntity(
            mesh: .generateSphere(radius: mode == .wall ? 0.002 : 0.0008),
            materials: [UnlitMaterial(color: .green)]
        )
        dot.position = [spot.right, spot.up, 0]
        board.addChild(dot)

        spotEntity = dot
        markedSpot = spot
        isSpotMarked = true
        lastDrift = nil
        log("spot marked")
    }

    /// Compares the marked spot with the same detail, aimed at again.
    func checkDrift() {
        guard let markedSpot, let spot = spotUnderCrosshair() else { return }

        let drift = spot.distance(to: markedSpot)
        lastDrift = drift
        report.addDriftCheck(drift, at: elapsedTime)
    }

    /// Where the crosshair lands on the wall or the paper.
    private func spotUnderCrosshair() -> PicturePose.Spot? {
        guard let pose = boardPose(), let ray = arView.ray(through: crosshair) else { return nil }
        return pose.spot(alongRayFrom: ray.origin, direction: ray.direction)
    }

    // MARK: - Watching the camera

    /// Looks at the AR session ten times a second and notes down once a second.
    private func watch() async {
        var lastSample: TimeInterval = -1
        var lastDetails: TimeInterval = -1

        while !Task.isCancelled {
            updateStatus()
            if let frame = arView.session.currentFrame {
                lookForPage(frame)

                // The clock starts again after "Start over".
                if elapsedTime < lastSample {
                    lastSample = -1
                    lastDetails = -1
                }
                if elapsedTime >= lastDetails + 0.25 {
                    lastDetails = elapsedTime
                    updateDetails(frame)
                }
                if elapsedTime >= lastSample + 1 {
                    lastSample = elapsedTime
                    report.add(sample(of: frame))
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func updateStatus() {
        let permission = AVCaptureDevice.authorizationStatus(for: .video)
        let isBlocked = permission == .denied || permission == .restricted
        if isBlocked != cameraIsBlocked {
            cameraIsBlocked = isBlocked
        }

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

    private func sample(of frame: ARFrame) -> TestReport.Sample {
        let pose = boardPose()
        let cameraPosition = frame.camera.transform.position
        var sample = TestReport.Sample(
            time: elapsedTime,
            tracking: trackingStatus,
            surface: target.rawValue,
            featurePoints: frame.rawFeaturePoints?.points.count ?? 0,
            distance: pose.map { length(cameraPosition - $0.center) },
            angle: pose?.viewingAngle(from: cameraPosition),
            correction: correction()
        )
        if mode == .paper, pageLook.page != nil {
            sample.page = TestReport.PageSample(
                status: pageLook.status.rawValue,
                edgesVisible: pageLook.edgesVisible,
                shift: pageLook.shift,
                mismatch: pageLook.mismatch,
                milliseconds: pageLook.milliseconds
            )
        }
        return sample
    }

    /// How far ARKit has moved the anchor since it was placed.
    private func correction() -> Float? {
        guard let anchor, let now = currentAnchorTransform() else { return nil }
        return length(now.position - anchor.transform.position)
    }

    // MARK: - Reading the AR session

    private var crosshair: CGPoint {
        CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
    }

    /// The surface in the middle of the screen, and how a picture would sit on it.
    private func surfaceUnderCrosshair() -> (pose: PicturePose, target: Target)? {
        guard !arView.bounds.isEmpty, let frame = arView.session.currentFrame else { return nil }

        // Best first: a surface ARKit has measured, then its quick guess, then
        // the endless version of a surface it has only seen part of.
        let guessAlignment: ARRaycastQuery.TargetAlignment = mode == .wall ? .vertical : .horizontal
        let attempts: [(ARRaycastQuery.Target, ARRaycastQuery.TargetAlignment, Target)] = [
            (.existingPlaneGeometry, .any, .measured),
            (.estimatedPlane, guessAlignment, .guessed),
            (.existingPlaneInfinite, guessAlignment, .extended),
        ]
        for (allowing, alignment, target) in attempts {
            let results = arView.raycast(from: crosshair, allowing: allowing, alignment: alignment)
            guard let hit = results.first?.worldTransform else { continue }

            // The camera's place, turned to match an upright phone.
            let camera = frame.camera.viewMatrix(for: .portrait).inverse
            let pose = PicturePose(
                surfacePoint: hit.position,
                surfaceNormal: hit.yAxis,
                cameraPosition: camera.position,
                cameraUp: camera.yAxis
            )
            return (pose, target)
        }
        return nil
    }

    /// Where ARKit thinks the anchor is now. It keeps improving its map of the
    /// room, so this can differ from where the anchor was placed.
    private func currentAnchorTransform() -> simd_float4x4? {
        guard let anchor else { return nil }
        return arView.session.currentFrame?.anchors.first { $0.identifier == anchor.identifier }?.transform
    }

    private func boardPose() -> PicturePose? {
        currentAnchorTransform().map { PicturePose($0 * board.transform.matrix) }
    }

    // MARK: - Developer view

    private func updateDeveloperMarks() {
        arView.debugOptions = showsDeveloperView ? [.showFeaturePoints] : []
        edgeMarks.entity.isEnabled = showsDeveloperView && mode == .paper && isPlaced
    }

    private func updateDetails(_ frame: ARFrame) {
        let cameraTransform = frame.camera.transform
        roomMap.add(frame.rawFeaturePoints, camera: cameraTransform.position, at: elapsedTime)
        guard showsDeveloperView else { return }

        updateDeveloperMarks()
        let pose = boardPose()
        let size = pictureSize
        details = DeveloperDetails(
            points: roomMap.points,
            path: roomMap.path,
            boardCorners: pose.map { Page(pose: $0, width: size.width, height: size.height).corners } ?? [],
            pointsInView: frame.rawFeaturePoints?.points.count ?? 0,
            planes: frame.anchors.filter { $0 is ARPlaneAnchor }.count,
            mapQuality: frame.worldMappingStatus.summary,
            distance: pose.map { length(cameraTransform.position - $0.center) },
            angle: pose?.viewingAngle(from: cameraTransform.position),
            correction: correction(),
            graph: report.recentMovement(seconds: 30)
        )
    }

    /// Marks this moment in the report, to look at later.
    func flag() {
        log("FLAGGED by the tester")
    }

    // MARK: - The report

    func reportText() -> String {
        report.text(device: deviceText, picture: pictureText)
    }

    /// Writes everything that was recorded to a file and returns its place.
    func saveData() -> URL? {
        let data = report.data(
            device: deviceText,
            picture: pictureText,
            roomPoints: roomMap.points,
            phonePath: roomMap.path
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wall-ar-test-data.json")
        do {
            try data?.write(to: url)
            return data == nil ? nil : url
        } catch {
            log("could not save the data: \(error.localizedDescription)")
            return nil
        }
    }

    private var deviceText: String {
        "\(UIDevice.modelIdentifier), iOS \(UIDevice.current.systemVersion)"
    }

    private var pictureText: String {
        let size = pictureSize
        var parts = [
            "\(mode.rawValue.lowercased()) mode",
            picture.name,
            "\(centimetres(size.width)) x \(centimetres(size.height)) cm",
            "hand in front \(showsPeopleInFront ? "on" : "off")",
        ]
        if let page = pageLook.page {
            parts.append("page \(pageSizeText(page)) \(pageLook.isMeasured ? "measured" : "estimated")")
        }
        return parts.joined(separator: ", ")
    }

    private var elapsedTime: TimeInterval {
        Date().timeIntervalSince(startTime)
    }

    private func log(_ text: String) {
        report.addEvent(text, at: elapsedTime)
    }

    private func centimetres(_ metres: Float, digits: Int = 0) -> String {
        String(format: "%.\(digits)f", metres * 100)
    }
}

/// Tells ARKit to look for the same room again after a pause, such as a phone
/// call, instead of beginning a new map.
private final class MapKeeper: NSObject, ARSessionDelegate {
    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool {
        true
    }
}

// MARK: - Small helpers

extension PageWorker.Output {
    /// The share of the page's edges that can be seen, from 0 to 1.
    var edgesVisible: Float {
        let places = sides.count * EdgeFinder.placesPerSide
        guard places > 0 else { return 0 }
        return Float(sides.map(\.points.count).reduce(0, +)) / Float(places)
    }
}

private extension ARFrame.WorldMappingStatus {
    var summary: String {
        switch self {
        case .notAvailable: return "none"
        case .limited: return "limited"
        case .extending: return "growing"
        case .mapped: return "good"
        @unknown default: return "unknown"
        }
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
