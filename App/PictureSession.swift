import ARKit
import AVFoundation
import RealityKit
import UIKit

/// Runs the AR camera and keeps the picture in place, on a wall or on paper.
///
/// It brings the parts together: SurfaceFinder finds the wall or table,
/// SceneBoard holds the picture in the 3D scene, PageWorker finds the paper and
/// the hands, and TestReport keeps notes for the developer view.
@MainActor
final class PictureSession: ObservableObject {
    enum Mode: String, CaseIterable {
        case wall = "Wall"
        case paper = "Paper"
    }

    /// How a hand in front of the picture is found.
    enum HandMethod: String, CaseIterable {
        case off = "Off"
        /// ARKit's people detection. It doesn't know pens.
        case apple = "Apple"
        /// HandMask. It sees everything that differs from the page.
        case ours = "Ours"
    }

    // What the screen shows.
    @Published private(set) var trackingStatus = "Starting"
    @Published private(set) var target = SurfaceFinder.Quality.nothing
    @Published private(set) var isPlaced = false
    @Published private(set) var isFindingPage = false
    @Published private(set) var isOpeningWall = false
    @Published private(set) var pageLook = PageWorker.Output()
    @Published private(set) var isSpotMarked = false
    @Published private(set) var lastDrift: Float?
    @Published private(set) var cameraIsBlocked = false
    @Published private(set) var picture = TestPicture.grid
    @Published private(set) var isPreparingPicture = false
    @Published private(set) var details = DeveloperDetails()
    @Published private(set) var hasSavedWall = SavedWall.exists
    /// A short message about something that just happened.
    @Published private(set) var notice: String?

    // What the person can change.
    @Published var mode = Mode.wall {
        didSet { if mode != oldValue { changeMode() } }
    }
    @Published var layout = PictureLayout() {
        didSet { if layout != oldValue { updatePicture() } }
    }
    /// 0 is invisible, 1 is solid.
    @Published var opacity: Float = 0.7 {
        didSet { updatePicture() }
    }
    @Published var filter = PictureFilter() {
        didSet { if filter != oldValue { preparePicture() } }
    }
    @Published var handMethods: [Mode: HandMethod] = [.wall: .apple, .paper: .ours] {
        didSet { changeHandMethod() }
    }
    /// Fingers on the screen don't move the picture while it's locked.
    @Published var isLocked = false
    @Published var isHidden = false {
        didSet { updateVisibility() }
    }
    /// Switches the picture on and off, to compare the drawing with it.
    @Published var isBlinking = false {
        didSet { updateVisibility() }
    }
    @Published var lightIsOn = false {
        didSet { updateLight() }
    }
    @Published var showsDeveloperMarks = false {
        didSet { updateDeveloperMarks() }
    }

    var cameraView: UIView { arView }

    private let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private let board: SceneBoard
    private let surfaceFinder: SurfaceFinder
    private let touches = TouchHandler()
    private let mapKeeper = MapKeeper()

    private let pageWorker = PageWorker()
    private var workerIsBusy = false
    /// Goes up when the scene is cleared, so that late answers are ignored.
    private var sceneNumber = 0

    private let preparer = PicturePreparer()
    private var preparedImage = TestPicture.grid.image
    private var preparation: Task<Void, Never>?

    private var markedSpot: PicturePose.Spot?
    /// Set while a picture hangs on a guessed wall that may still improve.
    private var guessedWall: (pose: PicturePose, viewer: Vector)?
    private var wallToOpen: SavedWall?
    private var noticeTask: Task<Void, Never>?

    private var report = TestReport()
    private var roomMap = RoomMap()
    private var startTime = Date()
    private var watchTask: Task<Void, Never>?

    init() {
        board = SceneBoard(arView: arView)
        surfaceFinder = SurfaceFinder(arView: arView)
    }

    var handMethod: HandMethod { handMethods[mode] ?? .off }

    /// Older iPhones can't do Apple's people detection.
    static let availableHandMethods = HandMethod.allCases.filter {
        $0 != .apple || ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentation)
    }

    // MARK: - Starting and stopping

    func start() {
        guard watchTask == nil else { return }

        touches.onMove = { [weak self] in self?.movePicture(from: $0, to: $1) }
        touches.onZoom = { [weak self] in self?.zoomPicture(by: $0) }
        touches.onRotate = { [weak self] in self?.rotatePicture(by: $0) }
        touches.install(on: arView)

        arView.session.delegate = mapKeeper
        UIApplication.shared.isIdleTimerDisabled = true
        runCamera()
        updatePicture()
        watchTask = Task { await watch() }
    }

    /// Forgets the room and the picture's place, and begins a new test.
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
        runCamera()
        log("changed to \(mode.rawValue.lowercased()) mode")
    }

    private func runCamera(options: ARSession.RunOptions = [], map: ARWorldMap? = nil) {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.vertical, .horizontal]
        configuration.initialWorldMap = map
        // Without depth, because the picture is always behind the hand.
        if handMethod == .apple, Self.availableHandMethods.contains(.apple) {
            configuration.frameSemantics.insert(.personSegmentation)
        }
        arView.session.run(configuration, options: options)
    }

    // MARK: - Placing the picture

    /// Pins the picture to the wall where the crosshair points, or moves it there.
    func placeOnWall() {
        guard let surface = findSurface(), let frame = arView.session.currentFrame else { return }

        clearScene()
        layout.right = 0
        layout.up = 0
        board.place(at: surface.pose)
        if surface.quality != .measured {
            guessedWall = (surface.pose, frame.camera.transform.position)
        }
        didPlace()
        log("picture placed, surface \(surface.quality.rawValue), \(centimetres(layout.width)) cm wide")
    }

    /// Looks for a sheet of paper until it's found.
    func findPage() {
        clearScene()
        layout.center()
        isFindingPage = true
        log("looking for the page")
    }

    func stopFindingPage() {
        clearScene()
        log("stopped looking")
    }

    private func didPlace() {
        isPlaced = true
        isFindingPage = false
        updatePicture()
        updateDeveloperMarks()
    }

    private func clearScene() {
        board.remove()
        markedSpot = nil
        guessedWall = nil
        wallToOpen = nil
        isPlaced = false
        isFindingPage = false
        isOpeningWall = false
        isSpotMarked = false
        lastDrift = nil
        pageLook = PageWorker.Output()
        updateDeveloperMarks()

        sceneNumber += 1
        Task { await pageWorker.reset() }
    }

    private func findSurface() -> SurfaceFinder.Surface? {
        surfaceFinder.surface(guessing: mode == .wall ? .vertical : .horizontal)
    }

    /// Moves the picture from a guessed wall to the real one, once ARKit has
    /// measured it.
    private func improveGuessedWall() {
        guard let guess = guessedWall,
              let wall = surfaceFinder.measuredWall(near: guess.pose, seenFrom: guess.viewer),
              let anchor = board.anchor
        else { return }

        // The board hangs on the anchor, so its place is relative to that.
        let moved = length(wall.center - guess.pose.center)
        board.transform = anchor.transform.inverse * simd_float4x4(wall)
        guessedWall = nil
        restartHandMask()
        log("wall measured, picture moved \(centimetres(moved, digits: 1)) cm onto it")
    }

    // MARK: - The picture

    func use(_ newPicture: TestPicture) {
        picture = newPicture
        preparePicture()
        log("picture changed to \(newPicture.name)")
    }

    /// Applies the style in the background. Only the latest request counts.
    private func preparePicture() {
        preparation?.cancel()
        isPreparingPicture = true
        preparation = Task {
            // Wait a moment, because a slider sends many changes.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }

            let image = await preparer.prepare(picture, with: filter)
            guard !Task.isCancelled else { return }

            preparedImage = image ?? picture.image
            isPreparingPicture = false
            updatePicture()
        }
    }

    private var pictureSize: (width: Float, height: Float) {
        layout.size(shape: picture.shape, page: mode == .paper ? pageLook.page : nil)
    }

    private func updatePicture() {
        let size = pictureSize
        board.picture.show(preparedImage, size: [size.width, size.height], opacity: opacity)
        board.layOutPicture(layout)
        updateHandMask()
    }

    private func updateVisibility() {
        let blinkedOff = isBlinking && Int(elapsedTime / 0.6) % 2 == 1
        board.picture.entity.isEnabled = !isHidden && !blinkedOff
    }

    private func movePicture(from start: CGPoint, to end: CGPoint) {
        guard !isLocked, let from = spot(at: start), let to = spot(at: end) else { return }
        layout.right += to.right - from.right
        layout.up += to.up - from.up
    }

    private func zoomPicture(by factor: Float) {
        guard !isLocked, isPlaced else { return }
        layout.zoom(by: factor)
    }

    private func rotatePicture(by angle: Float) {
        guard !isLocked, isPlaced else { return }
        layout.rotate(by: angle)
    }

    private func updateLight() {
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera,
              camera.hasTorch, (try? camera.lockForConfiguration()) != nil
        else {
            show(notice: "The light can't be used right now.")
            return
        }
        camera.torchMode = lightIsOn ? .on : .off
        camera.unlockForConfiguration()
    }

    // MARK: - Following the paper and the hand

    /// Gives the worker the next camera picture, if it's ready for one.
    private func startLook(_ frame: ARFrame) {
        guard !workerIsBusy, let job = nextJob() else { return }

        // Until the page has an anchor, places are measured from the room's origin.
        var origin = matrix_identity_float4x4
        if board.isPlaced {
            guard let anchor = board.anchorTransform(in: frame) else { return }
            // On paper the tracker moves the page itself. A wall has a fixed board.
            origin = mode == .paper ? anchor : anchor * board.transform
        }
        let input = PageWorker.Input(
            picture: frame.capturedImage,
            camera: CameraView(frame.camera, relativeTo: origin),
            time: frame.timestamp,
            job: job,
            findsHands: handMethod == .ours
        )

        let number = sceneNumber
        workerIsBusy = true
        Task {
            let output = await pageWorker.look(input)
            if number == sceneNumber {
                await use(output)
            }
            workerIsBusy = false
        }
    }

    private func nextJob() -> PageWorker.Input.Job? {
        switch mode {
        case .paper where isFindingPage:
            return findSurface().map { .find(on: $0.pose) }
        case .paper where pageLook.page != nil:
            return .follow
        case .wall where isPlaced && handMethod == .ours:
            return .watchWall(watchedWall)
        default:
            return nil
        }
    }

    /// The part of the wall that's checked for hands: the picture and a bit
    /// around it, so that a hand can be seen reaching in.
    private var watchedWall: Page {
        let size = pictureSize
        let diagonal = (size.width * size.width + size.height * size.height).squareRoot()
        return Page(
            pose: PicturePose(
                center: Vector(layout.right, layout.up, 0),
                right: Vector(1, 0, 0),
                up: Vector(0, 1, 0),
                normal: Vector(0, 0, 1)
            ),
            width: diagonal * 1.1,
            height: diagonal * 1.1
        )
    }

    private func use(_ look: PageWorker.Output) async {
        let old = pageLook
        guard let page = look.page else {
            pageLook = look
            updateHandMask()
            return
        }

        if !board.isPlaced {
            let number = sceneNumber
            board.place(at: page.pose)
            await pageWorker.makePageTheOrigin()
            guard number == sceneNumber else { return } // Cleared in the meantime.
            pageLook = look
            didPlace()
            log("page found, \(pageSizeText(page)), \(Int(look.milliseconds)) ms")
            return
        }

        pageLook = look
        board.transform = simd_float4x4(page.pose)
        if showsDeveloperMarks {
            board.edgeMarks.update(page: page, sides: look.sides)
        }
        if old.page?.width != page.width || old.page?.height != page.height {
            updatePicture()
        } else {
            updateHandMask()
        }
        logChanges(from: old, to: look, page: page)
    }

    private func logChanges(from old: PageWorker.Output, to look: PageWorker.Output, page: Page) {
        if look.isMeasured && !old.isMeasured {
            log("page measured from \(look.viewCount) views, \(pageSizeText(page))")
        }
        if let oldPage = old.page, old.shift > 0 {
            let distance = page.largestCornerDistance(to: oldPage)
            if distance > 0.005 {
                log("page moved \(centimetres(distance, digits: 1)) cm")
            }
        }
        if look.status != old.status, old.status != .searching {
            log("page: \(look.status.rawValue)")
        }
    }

    private func changeHandMethod() {
        runCamera()
        restartHandMask()
        log("hand mask: \(handMethod.rawValue.lowercased())")
    }

    private func restartHandMask() {
        pageLook.covered = nil
        updateHandMask()
        Task { await pageWorker.resetHandMask() }
    }

    private func updateHandMask() {
        guard handMethod == .ours, let covered = pageLook.covered, pageLook.coveredShare > 0 else {
            board.picture.applyMask(nil)
            return
        }
        let watched = pageLook.page ?? watchedWall
        // A watched part of a wall is centred on the picture already.
        var placeOnWatched = layout
        if mode == .wall {
            placeOnWatched.right = 0
            placeOnWatched.up = 0
        }
        board.picture.applyMask(MaskPicture(
            isCovered: covered,
            pageWidth: watched.width,
            pageHeight: watched.height,
            layout: placeOnWatched,
            pictureSize: pictureSize
        ))
    }

    func pageSizeText(_ page: Page) -> String {
        let size = "\(centimetres(page.width, digits: 1)) x \(centimetres(page.height, digits: 1)) cm"
        return page.standardSize.map { "\(size) (\($0.name))" } ?? size
    }

    // MARK: - Saving a wall

    /// Saves the room and the picture, to go on with a mural another day.
    func saveWall() {
        let session = arView.session
        Task {
            do {
                let map = try await session.currentWorldMap()
                try SavedWall(
                    map: map,
                    picture: picture,
                    layout: layout,
                    filter: filter,
                    opacity: opacity,
                    board: board.transform
                ).save()
                hasSavedWall = true
                show(notice: "Wall saved.")
                log("wall saved, map \(session.currentFrame?.worldMappingStatus.summary ?? "none")")
            } catch {
                show(notice: "Couldn't save. Look around the room a little more, then try again.")
                log("wall not saved: \(error.localizedDescription)")
            }
        }
    }

    func openSavedWall() {
        do {
            guard let wall = try SavedWall.open() else { throw CocoaError(.fileReadCorruptFile) }

            mode = .wall
            clearScene()
            picture = wall.picture
            layout = wall.layout
            opacity = wall.opacity
            filter = wall.filter
            preparePicture()
            wallToOpen = wall
            isOpeningWall = true
            runCamera(options: [.resetTracking, .removeExistingAnchors], map: wall.map)
            log("opening the saved wall")
        } catch {
            show(notice: "The saved wall couldn't be opened.")
            log("wall not opened: \(error.localizedDescription)")
        }
    }

    /// Hangs the picture back up as soon as ARKit recognizes the room.
    private func finishOpeningWall(_ frame: ARFrame) {
        guard let wall = wallToOpen, case .normal = frame.camera.trackingState,
              let anchor = frame.anchors.first(where: { $0.name == SceneBoard.anchorName })
        else { return }

        board.attach(to: anchor, transform: wall.board)
        wallToOpen = nil
        isOpeningWall = false
        didPlace()
        log("saved wall found again")
    }

    // MARK: - Measuring drift

    /// Remembers a real detail under the crosshair and puts a green dot on it.
    func markSpot() {
        guard let spot = spot(at: surfaceFinder.crosshair) else { return }

        board.showSpot(spot, radius: mode == .wall ? 0.002 : 0.0008)
        markedSpot = spot
        isSpotMarked = true
        lastDrift = nil
        log("spot marked")
    }

    /// Compares the marked spot with the same detail, aimed at again.
    func checkDrift() {
        guard let markedSpot, let spot = spot(at: surfaceFinder.crosshair) else { return }

        let drift = spot.distance(to: markedSpot)
        lastDrift = drift
        report.addDriftCheck(drift, at: elapsedTime)
    }

    /// Moves the picture so that the marked spot lies under the crosshair
    /// again. Useful after a long pause, when the picture is a little off.
    func realign() {
        guard let markedSpot, let spot = spot(at: surfaceFinder.crosshair) else { return }

        layout.right += spot.right - markedSpot.right
        layout.up += spot.up - markedSpot.up
        self.markedSpot = spot
        board.showSpot(spot, radius: mode == .wall ? 0.002 : 0.0008)
        lastDrift = nil
        log("picture aligned again, moved \(centimetres(spot.distance(to: markedSpot), digits: 1)) cm")
    }

    /// The place on the wall or the paper under a point on the screen.
    private func spot(at point: CGPoint) -> PicturePose.Spot? {
        guard let frame = arView.session.currentFrame, let pose = board.pose(in: frame),
              let ray = arView.ray(through: point) else { return nil }
        return pose.spot(alongRayFrom: ray.origin, direction: ray.direction)
    }

    // MARK: - Watching the camera

    /// Runs as long as the app does. Every camera picture goes to the worker,
    /// and slower jobs get their turn less often.
    private func watch() async {
        var lastStatus: TimeInterval = -1
        var lastDetails: TimeInterval = -1
        var lastSample: TimeInterval = -1

        while !Task.isCancelled {
            // The clock starts again after "Start over".
            if elapsedTime < lastStatus {
                (lastStatus, lastDetails, lastSample) = (-1, -1, -1)
            }
            if isBlinking {
                updateVisibility()
            }
            if elapsedTime >= lastStatus + 0.1 {
                lastStatus = elapsedTime
                updateStatus()
                improveGuessedWall()
            }
            if let frame = arView.session.currentFrame {
                startLook(frame)
                if isOpeningWall {
                    finishOpeningWall(frame)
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
            try? await Task.sleep(for: .milliseconds(33))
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

        let newTarget = findSurface()?.quality ?? .nothing
        if newTarget != target {
            target = newTarget
        }
    }

    private func sample(of frame: ARFrame) -> TestReport.Sample {
        let pose = board.pose(in: frame)
        let cameraPosition = frame.camera.transform.position
        var sample = TestReport.Sample(
            time: elapsedTime,
            tracking: trackingStatus,
            surface: target.rawValue,
            featurePoints: frame.rawFeaturePoints?.points.count ?? 0,
            distance: pose.map { length(cameraPosition - $0.center) },
            angle: pose?.viewingAngle(from: cameraPosition),
            correction: board.correction(in: frame)
        )
        sample.temperature = ProcessInfo.processInfo.thermalState.summary
        sample.covered = pageLook.covered == nil ? nil : pageLook.coveredShare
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

    private func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notice = nil }
        }
    }

    // MARK: - Developer view

    private func updateDeveloperMarks() {
        arView.debugOptions = showsDeveloperMarks ? [.showFeaturePoints] : []
        board.edgeMarks.entity.isEnabled = showsDeveloperMarks && mode == .paper && isPlaced
    }

    private func updateDetails(_ frame: ARFrame) {
        let cameraPosition = frame.camera.transform.position
        roomMap.add(frame.rawFeaturePoints, camera: cameraPosition, at: elapsedTime)
        guard showsDeveloperMarks else { return }

        let pose = board.pose(in: frame)
        let size = pictureSize
        details = DeveloperDetails(
            points: roomMap.points,
            path: roomMap.path,
            boardCorners: pose.map { Page(pose: $0, width: size.width, height: size.height).corners } ?? [],
            pointsInView: frame.rawFeaturePoints?.points.count ?? 0,
            planes: frame.anchors.filter { $0 is ARPlaneAnchor }.count,
            mapQuality: frame.worldMappingStatus.summary,
            temperature: ProcessInfo.processInfo.thermalState.summary,
            distance: pose.map { length(cameraPosition - $0.center) },
            angle: pose?.viewingAngle(from: cameraPosition),
            correction: board.correction(in: frame),
            graph: report.recentMovement(seconds: 30)
        )
    }

    /// Marks this moment in the report, to look at later.
    func flag() {
        log("FLAGGED by the tester")
        show(notice: "Moment flagged in the report.")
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
            show(notice: "Couldn't save the data.")
            return nil
        }
    }

    private var deviceText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "\(UIDevice.modelIdentifier), iOS \(UIDevice.current.systemVersion), app \(version ?? "?")"
    }

    private var pictureText: String {
        let size = pictureSize
        var parts = [
            "\(mode.rawValue.lowercased()) mode",
            "\(picture.name) as \(filter.style.rawValue.lowercased())",
            "\(centimetres(size.width)) x \(centimetres(size.height)) cm",
            "hand mask \(handMethod.rawValue.lowercased())",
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

private extension ProcessInfo.ThermalState {
    var summary: String {
        switch self {
        case .nominal: return "cool"
        case .fair: return "warm"
        case .serious: return "hot"
        case .critical: return "too hot"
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
