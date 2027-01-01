import ARKit
import AVFoundation
import RealityKit
import UIKit

/// Runs the AR camera and keeps the picture in place, on a surface or on paper.
///
/// It brings the parts together: SurfaceFinder finds the wall or table,
/// SceneBoard holds the picture in the 3D scene, PageWorker finds the paper,
/// PenWorker finds the pen in the hand, and TestReport keeps notes for the developer view.
@MainActor
final class PictureSession: ObservableObject {
    enum Mode: String, CaseIterable {
        /// A wall, a table, or anything else that's flat and stays where it is.
        case surface = "Surface"
        case paper = "Paper"
    }

    // What the screen shows.
    @Published private(set) var trackingStatus = "Starting"
    @Published private(set) var target = SurfaceFinder.Quality.nothing
    @Published private(set) var isPlaced = false
    @Published private(set) var isFindingPage = false
    @Published private(set) var isOpeningWall = false
    /// The latest page look for the screen. It's updated less often than the
    /// picture itself, because drawing the buttons again costs time.
    @Published private(set) var pageLook = PageWorker.Output()
    /// Whether the page is being looked at from all sides, with a drawing that
    /// shows where to go.
    @Published private(set) var isScanning = false
    @Published private(set) var isSpotMarked = false
    @Published private(set) var lastDrift: Float?
    @Published private(set) var cameraIsBlocked = false
    /// ARKit doesn't recognize the room, and the picture on the wall needs it.
    @Published private(set) var cannotFindRoom = false
    @Published private(set) var picture = TestPicture.grid
    @Published private(set) var isPreparingPicture = false
    @Published private(set) var details = DeveloperDetails()
    /// When the saved wall was saved. Nil if there is none.
    @Published private(set) var wallSavedAt = SavedWall.savedAt
    @Published private(set) var isSavingWall = false
    /// The picture lies on a table instead of hanging on a wall.
    @Published private(set) var isOnTable = false
    /// A short message about something that just happened.
    @Published private(set) var notice: String?
    /// Advice while something makes the picture less steady.
    @Published private(set) var tip: String?
    /// What is being recorded right now.
    @Published private(set) var recording: VideoRecorder.Kind?
    /// The latest recording, ready to be shared. A test clip has two parts if
    /// the app was left in between.
    @Published private(set) var finishedRecordings: [FinishedRecording] = []

    struct FinishedRecording {
        var kind: VideoRecorder.Kind
        /// The video. In a test clip it holds the tracking data too.
        var file: URL
    }

    // What the person can change.
    @Published var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .surface {
        didSet { if mode != oldValue { changeMode() } }
    }
    @Published var layout = PictureLayout() {
        didSet { if layout != oldValue { changeLayout() } }
    }
    /// 0 is invisible, 1 is solid.
    @Published var opacity: Float = 0.7 {
        didSet { updatePicture() }
    }
    @Published var filter = PictureFilter() {
        didSet { if filter != oldValue { preparePicture() } }
    }
    /// Leaves out the picture where a hand or its pen is in front of it. ARKit
    /// does that for the hand, and the picture's own mask for the pen.
    @Published var masksHand = true {
        didSet { if masksHand != oldValue { changeHandMask() } }
    }
    /// Which masks are used, to compare them. Only the developer view changes it.
    @Published var maskLayers = MaskLayers.ours {
        didSet {
            guard maskLayers != oldValue else { return }
            if (oldValue == .ours) != (maskLayers == .ours) {
                // Apple's detection goes on or off, which runs the camera again. The
                // room and the anchors stay, but the hand is looked for afresh.
                restartHandMask()
                runCamera()
            } else {
                penLook = nil
                updateAppleMask()
                updateHandMask()
            }
            log("masks: \(maskLayers.rawValue.lowercased())")
        }
    }
    enum MaskLayers: String, CaseIterable {
        case ours = "Ours", apple = "Apple", both = "Both"
    }
    /// Draws square fields over the photo, to copy it field by field.
    @Published var showsGrid = false {
        didSet { if showsGrid != oldValue { preparePicture() } }
    }
    /// Fingers on the screen don't move the picture while it's locked.
    @Published var isLocked = false
    @Published var isHidden = false {
        didSet { updateVisibility() }
    }
    @Published var lightIsOn = false {
        didSet { updateLight() }
    }
    @Published var showsDeveloperMarks = false {
        didSet { updateDeveloperMarks() }
    }

    /// What fingers do and how large the camera view is. The camera itself
    /// never zooms, so the page stays in view for the app.
    @Published private(set) var zoom = ViewZoom() {
        didSet { if zoom != oldValue { showZoom() } }
    }
    /// The 0.5 lens, which sees more of the table.
    @Published var usesWideLens = false {
        didSet { if usesWideLens != oldValue { changeLens() } }
    }

    /// Holds the camera view, which can be larger than the screen.
    let cameraView = UIView()

    private let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private let board: SceneBoard
    /// Moves the picture smoothly to where the page is.
    private var glide = Glide()
    private let surfaceFinder: SurfaceFinder
    private let touches = TouchHandler()
    private let mapKeeper = MapKeeper()
    private let handOverlay = HandOverlay()

    private let pageWorker = PageWorker()
    private var workerIsBusy = false
    /// For the scan drawing.
    let scanModel = ScanModel()
    /// The latest page look, for the picture in the scene.
    private var look = PageWorker.Output()
    private var lastFrameTime: TimeInterval = 0
    private let penWorker = PenWorker()
    private var penWorkerIsBusy = false
    /// The latest look for the pen, on iPhones with Apple's people detection.
    private var penLook: PenWorker.Output?
    private var lastPenFrame: TimeInterval = 0
    private var lastRestless: TimeInterval = 0
    /// The camera picture that was handled last.
    private var lastWatchedFrame: TimeInterval = 0
    /// Set when the picture was moved on a surface, so the mask has to learn
    /// again. Only for iPhones without Apple's people detection.
    private var maskIsOutdated = false
    private var lastLayoutChange = Date()
    private var lastFollowed: TimeInterval = 0
    /// Goes up when the scene is cleared, so that late answers are ignored.
    private var sceneNumber = 0
    private var lostRoom = LostRoom()

    private let preparer = PicturePreparer()
    private var preparedImage = TestPicture.grid.image
    private var preparation: Task<Void, Never>?

    private var markedSpot: PicturePose.Spot?
    /// Set while a picture hangs on a guessed wall that may still improve.
    private var guessedWall: (pose: PicturePose, viewer: Vector, time: Date)?
    /// Set while ARKit looks for a saved wall. Frames up to `after` are from before.
    private var wallToOpen: (wall: SavedWall, after: TimeInterval)?
    private var noticeTask: Task<Void, Never>?

    private var coach = Coach()
    private var recorder: VideoRecorder?
    private var recorderIsBusy = false
    private var lastRecordedPicture: TimeInterval = 0
    private var testClip: TestClip?
    private var roomNotes = RoomNotes()
    private let recordingKeeper = RecordingKeeper()
    /// The camera's time at the first picture of the recording.
    private var recordingStart: TimeInterval?
    /// A test clip was cut off because the app was left.
    private var clipWasCutOff = false

    private var report = TestReport()
    private let reportKeeper = ReportKeeper()
    private var roomMap = RoomMap()
    private var startTime = Date()
    private var watchTask: Task<Void, Never>?

    init() {
        board = SceneBoard(arView: arView)
        surfaceFinder = SurfaceFinder(arView: arView)
    }

    /// Older iPhones can't do Apple's people detection.
    private static let canFindPeople =
        ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentation)
    /// Whether Apple's people detection is in use.
    private var findsPeople: Bool { Self.canFindPeople && maskLayers != .ours }

    // MARK: - Starting and stopping

    func start() {
        guard watchTask == nil else { return }

        touches.onMove = { [weak self] in self?.movePicture(from: $0, to: $1) }
        touches.onZoom = { [weak self] in self?.zoomPicture(by: $0, around: $1) }
        touches.onRotate = { [weak self] in self?.rotatePicture(by: $0) }
        cameraView.clipsToBounds = true
        arView.frame = cameraView.bounds
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cameraView.addSubview(arView)
        touches.install(on: arView)
        arView.layer.addSublayer(handOverlay.layer)

        arView.session.delegate = mapKeeper
        UIApplication.shared.isIdleTimerDisabled = true
        // Effects for solid objects. A flat picture doesn't need them, and they
        // warm up the phone.
        arView.renderOptions.formUnion([
            .disableMotionBlur, .disableDepthOfField, .disableCameraGrain, .disableGroundingShadows,
            .disableFaceMesh, .disableAREnvironmentLighting,
        ])
        runCamera()
        updatePicture()
        log("lenses for AR: \(Self.lensText)")
        watchTask = Task { await watch() }
    }

    /// Forgets the room and the picture's place, and begins a new test.
    func startOver() {
        clearScene()
        keepReport(isLast: true)
        report = TestReport()
        roomMap = RoomMap()
        startTime = Date()
        runCamera(options: [.resetTracking, .removeExistingAnchors])
        log("started, \(mode.rawValue.lowercased()) mode")
    }

    private func changeMode() {
        UserDefaults.standard.set(mode.rawValue, forKey: "mode")
        pageLook = PageWorker.Output()
        clearScene()
        runCamera()
        log("changed to \(mode.rawValue.lowercased()) mode")
    }

    /// Begins a new map of the room if ARKit doesn't recognize the old one.
    /// A page is simply looked for again, with the picture as it was on it.
    private func recoverRoom() {
        guard let frame = arView.session.currentFrame else { return }
        var isLost = false
        if case .limited(.relocalizing) = frame.camera.trackingState, !isOpeningWall {
            isLost = true
        }
        let work: LostRoom.Work = !isPlaced ? .nothing : mode == .paper ? .page : .wall
        let advice = lostRoom.update(isLost: isLost, work: work, time: frame.timestamp)
        if cannotFindRoom != (advice == .ask) {
            cannotFindRoom = advice == .ask
        }
        guard advice == .startFresh else { return }

        lostRoom = LostRoom()
        let looksForPage = isFindingPage || work == .page
        let oldLayout = layout
        clearScene()
        runCamera(options: [.resetTracking, .removeExistingAnchors])
        log("room not recognized, new map started")
        if looksForPage {
            findPage()
            layout = oldLayout
        }
    }

    private func runCamera(options: ARSession.RunOptions = []) {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.vertical, .horizontal]
        configuration.initialWorldMap = wallToOpen?.wall.map
        if let format = usesWideLens ? Self.wideFormat : Self.calmFormat(like: configuration.videoFormat) {
            configuration.videoFormat = format
        }
        // It's on even when no mask is used: changing it later runs the session
        // again, and on a bare wall ARKit can lose its place then. Only the mask
        // setting "Ours" turns it off.
        if findsPeople {
            configuration.frameSemantics.insert(.personSegmentation)
        }
        arView.session.run(configuration, options: options)
        updateAppleMask()

        // ARKit switches the light off when it starts, so it's set again after that.
        if lightIsOn {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                updateLight()
            }
        }
    }

    /// Without depth, because the picture is always behind the hand.
    private func updateAppleMask() {
        if masksHand, maskLayers == .apple || maskLayers == .both && penLook?.correctedHand == nil {
            arView.renderOptions.remove(.disablePersonOcclusion)
        } else {
            arView.renderOptions.insert(.disablePersonOcclusion)
        }
    }

    // MARK: - Lens and zoom

    /// Only some iPhones offer the 0.5 lens for AR.
    private static let wideFormat = ARWorldTrackingConfiguration.supportedVideoFormats.first {
        $0.captureDeviceType == .builtInUltraWideCamera
    }
    /// Thirty camera pictures a second instead of sixty. Each one is searched for
    /// people and drawn on the screen, so this spares the phone a lot of heat.
    private static func calmFormat(like format: ARConfiguration.VideoFormat) -> ARConfiguration.VideoFormat? {
        ARWorldTrackingConfiguration.supportedVideoFormats.first {
            $0.captureDeviceType == .builtInWideAngleCamera && $0.framesPerSecond == 30
                && $0.imageResolution == format.imageResolution
        }
    }
    static var hasWideLens: Bool { wideFormat != nil }

    private static var lensText: String {
        let names = ARWorldTrackingConfiguration.supportedVideoFormats.map { format in
            let lens = format.captureDeviceType.rawValue.replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "")
            return "\(lens) \(Int(format.imageResolution.width))x\(Int(format.imageResolution.height)) at \(format.framesPerSecond)"
        }
        return names.joined(separator: ", ")
    }

    private func changeLens() {
        runCamera()
        log(usesWideLens ? "0.5 lens" : "normal lens")
    }

    /// Enlarges the view, first of all the pen, or else the picture's middle.
    func setZoom(_ scale: CGFloat) {
        let screen = cameraView.bounds.size
        var place = CGPoint.zero
        if let target = placeToEnlarge(), !zoom.isOn {
            place = CGPoint(x: target.x - screen.width / 2, y: target.y - screen.height / 2)
        } else if zoom.isOn {
            place = CGPoint(x: -zoom.offset.x / zoom.scale, y: -zoom.offset.y / zoom.scale)
        }
        zoom.show(place, scale: scale, screen: screen)
        if scale > 1 {
            show(notice: "Only the view is larger. Drag to look around, the app still sees the whole page.")
        }
        log("view enlarged \(String(format: "%.1f", zoom.scale)) times")
    }

    private func placeToEnlarge() -> CGPoint? {
        guard isPlaced, let frame = arView.session.currentFrame, let pose = board.pose(in: frame) else { return nil }
        var place = SIMD2(layout.right, layout.up)
        if mode == .paper, let pen = penLook?.pen {
            place = pen.tip
        }
        guard let point = arView.project(pose.center + pose.right * place.x + pose.up * place.y),
              arView.bounds.contains(point) else { return nil }
        return point
    }

    private func showZoom() {
        // Around the middle: first larger, then moved.
        arView.transform = CGAffineTransform(
            a: zoom.scale, b: 0, c: 0, d: zoom.scale, tx: zoom.offset.x, ty: zoom.offset.y
        )
    }

    /// While the view is enlarged or the picture is locked, fingers move the view.
    private var fingersMoveView: Bool { zoom.isOn || isLocked }

    // MARK: - Placing the picture

    /// Pins the picture to the wall where the crosshair points, or moves it there.
    func placeOnWall() {
        guard let surface = findSurface(), let frame = arView.session.currentFrame else { return }

        clearScene()
        layout.right = 0
        layout.up = 0
        board.place(at: surface.pose)
        if surface.quality != .measured {
            guessedWall = (surface.pose, frame.camera.transform.position, Date())
        }
        didPlace()
        isOnTable = surface.pose.normal.y > 0.8
        log("picture placed, surface \(surface.quality.rawValue), \(centimetres(layout.width)) cm wide")
    }

    /// Looks for a sheet of paper until it's found.
    func findPage() {
        clearScene()
        layout.center()
        isFindingPage = true
        log("looking for the page")
    }

    /// Makes the picture as large as the page allows, straight and in its middle.
    /// Looks for the page first if it isn't known, also from a surface.
    func fitToPage() {
        if mode == .paper, look.page != nil {
            layout.center()
            Feedback.tap()
            show(notice: "The picture fits the page now.")
            log("fitted to the page")
        } else {
            mode = .paper
            findPage()
        }
    }

    /// Goes on without the views that are still missing.
    func skipScan() {
        log("scan skipped, \(look.scan.doneZones.count) of 4 sides saved")
        stopScan()
    }

    private func startScan(_ page: Page) {
        isScanning = true
        scanModel.state = look.scan
        scanModel.phone = nil
        board.outline.update(width: page.width, height: page.height)
        board.outline.entity.isEnabled = true
    }

    private func stopScan() {
        isScanning = false
        board.outline.entity.isEnabled = false
    }

    /// Brings the scan drawing up to date, and says when a side is saved.
    private func updateScan(from old: PageScan.State, page: Page) {
        guard isScanning else { return }
        if scanModel.state != look.scan {
            scanModel.state = look.scan
        }
        board.outline.update(width: page.width, height: page.height)

        let saved = look.scan.doneZones.subtracting(old.doneZones)
        guard !saved.isEmpty else { return }
        log("scan: \(saved.map(\.rawValue).joined(separator: ", ")) saved")
        if look.scan.isComplete {
            stopScan()
            Feedback.success()
            show(notice: "All sides saved. The page is \(pageSizeText(page)).")
        } else {
            Feedback.tap()
        }
    }

    /// Moves the small phone in the scan drawing.
    private func updateScanPhone(_ frame: ARFrame) {
        guard isScanning, let page = look.page, let pose = board.pose(in: frame) else { return }
        let direction = PageScan.Direction(
            of: frame.camera.transform.position,
            from: Page(pose: pose, width: page.width, height: page.height)
        )
        let old = scanModel.phone
        if old == nil || abs(direction.around - old!.around) > 1 || abs(direction.down - old!.down) > 1 {
            scanModel.phone = direction
        }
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
        Feedback.tap()
    }

    /// Gives up on finding the saved wall and begins a new map of the room.
    func cancelOpening() {
        clearScene()
        log("opening cancelled")
    }

    private func clearScene() {
        let wasOpening = isOpeningWall
        zoom = ViewZoom()
        board.remove()
        markedSpot = nil
        guessedWall = nil
        wallToOpen = nil
        isPlaced = false
        isFindingPage = false
        isOpeningWall = false
        isSpotMarked = false
        isOnTable = false
        stopScan()
        lastDrift = nil
        look = PageWorker.Output()
        pageLook = look
        penLook = nil
        updateDeveloperMarks()

        sceneNumber += 1
        Task {
            await pageWorker.reset()
            await penWorker.reset()
        }

        if wasOpening {
            // Otherwise ARKit keeps looking for the old room.
            runCamera(options: [.resetTracking, .removeExistingAnchors])
        }
    }

    private func findSurface() -> SurfaceFinder.Surface? {
        surfaceFinder.surface(guessing: mode == .surface ? .vertical : .horizontal)
    }

    /// Moves the picture from a guessed wall to the real one, once ARKit has
    /// measured it. This only happens shortly after placing, because a picture
    /// must not jump while someone is drawing.
    private func improveGuessedWall(_ frame: ARFrame) {
        guard let guess = guessedWall else { return }
        guard !isLocked, Date().timeIntervalSince(guess.time) < 15 else {
            guessedWall = nil
            return
        }
        guard let wall = surfaceFinder.measuredWall(near: guess.pose, seenFrom: guess.viewer),
              let anchor = board.anchorTransform(in: frame)
        else { return }

        // The board hangs on the anchor, so its place is relative to that.
        let moved = length(wall.center - guess.pose.center)
        board.transform = anchor.inverse * simd_float4x4(wall)
        guessedWall = nil
        restartHandMask()
        Task { await pageWorker.resetWall() }
        log("surface measured, picture moved \(centimetres(moved, digits: 1)) cm onto it")
    }

    // MARK: - The picture

    /// False while the test grid stands in for a photo.
    var hasPhoto: Bool { !picture.isTestGrid }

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

            let image = await preparer.prepare(
                picture, with: filter, showsGrid: showsGrid && hasPhoto
            )
            guard !Task.isCancelled else { return }

            preparedImage = image ?? picture.image
            isPreparingPicture = false
            updatePicture()
        }
    }

    private var pictureSize: (width: Float, height: Float) {
        layout.size(shape: picture.shape, page: mode == .paper ? look.page : nil)
    }

    private func changeLayout() {
        lastLayoutChange = Date()
        // The watched part of a wall moves along with the picture.
        maskIsOutdated = mode == .surface && masksHand && !findsPeople
        updatePicture()
    }

    private func updatePicture() {
        let size = pictureSize
        // On paper, the page's edges cut off what sticks out, and the picture bends
        // with the paper. A surface has no edges.
        let shape = (mode == .paper ? look.page : nil).map {
            layout.shapeOnPage(width: $0.width, height: $0.height, pictureSize: size, bend: look.bend)
        }
        board.picture.show(preparedImage, size: [size.width, size.height], shape: shape, opacity: opacity)
        board.layOutPicture(layout)
        updateHandMask()
    }

    private func updateVisibility() {
        board.picture.entity.isEnabled = !isHidden
    }

    private func movePicture(from start: CGPoint, to end: CGPoint) {
        if fingersMoveView {
            zoom.move(
                by: CGPoint(x: (end.x - start.x) * zoom.scale, y: (end.y - start.y) * zoom.scale),
                screen: cameraView.bounds.size
            )
            return
        }
        guard let from = spot(at: start), let to = spot(at: end) else { return }
        var moved = layout
        moved.right += to.right - from.right
        moved.up += to.up - from.up
        if mode == .paper, let page = look.page { moved.keepOnPage(width: page.width, height: page.height) }
        layout = moved
    }

    private func zoomPicture(by factor: Float, around point: CGPoint) {
        if fingersMoveView {
            let onScreen = arView.convert(point, to: cameraView)
            let screen = cameraView.bounds.size
            zoom.enlarge(
                by: CGFloat(factor),
                around: CGPoint(x: onScreen.x - screen.width / 2, y: onScreen.y - screen.height / 2), screen: screen
            )
            return
        }
        guard isPlaced else { return }
        layout.zoom(by: factor)
    }

    private func rotatePicture(by angle: Float) {
        guard !fingersMoveView, isPlaced else { return }
        layout.rotate(by: angle)
    }

    private func updateLight() {
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera,
              camera.hasTorch, (try? camera.lockForConfiguration()) != nil
        else {
            if lightIsOn { lightIsOn = false }
            show(notice: "The light can't be used right now.")
            return
        }
        camera.torchMode = lightIsOn ? .on : .off
        camera.unlockForConfiguration()
    }

    // MARK: - Following the paper and the hand

    /// Whether the page or surface has lain still for a while, with its edges in
    /// place. Then a few looks a second are enough to notice a push.
    private var isCalm: Bool {
        isPlaced && !isFindingPage && elapsedTime > lastRestless + 2
    }

    /// Notes when something moved or wasn't sure, see `isCalm`.
    private func noteRestlessness(_ new: PageWorker.Output) {
        let isSettled = mode == .surface
            ? new.shift < 0.002 : new.isMeasured && new.status == .following && new.shift < 0.003
        if !isSettled { lastRestless = elapsedTime }
    }

    /// The shortest time between two looks, in seconds. A hot phone gets a rest.
    private var lookInterval: TimeInterval {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal, .fair: return isCalm ? 0.09 : 0.025
        default: return 0.15
        }
    }

    private var isHot: Bool {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal, .fair: return false
        default: return true
        }
    }

    /// Gives the worker the next camera picture, if it's ready for one.
    private func startLook(_ frame: ARFrame) {
        // While ARKit is unsure where the phone is, the page would move wrongly.
        guard !workerIsBusy, case .normal = frame.camera.trackingState,
              frame.timestamp >= lastFrameTime + lookInterval,
              let job = nextJob()
        else { return }
        lastFrameTime = frame.timestamp

        if maskIsOutdated {
            // Wait until the picture lies still again.
            guard Date().timeIntervalSince(lastLayoutChange) > 0.4 else { return }
            maskIsOutdated = false
            restartHandMask()
        }

        guard let origin = placesOrigin(in: frame) else { return }
        let input = PageWorker.Input(
            picture: frame.capturedImage,
            camera: CameraView(frame.camera, relativeTo: origin),
            time: frame.timestamp,
            job: job,
            findsHands: masksHand && !findsPeople,
            people: masksHand && findsPeople ? frame.segmentationBuffer : nil
        )

        let boardBefore = board.transform
        let number = sceneNumber
        workerIsBusy = true
        Task {
            let output = await pageWorker.look(input)
            if number == sceneNumber {
                noteRestlessness(output)
                if let shift = output.wallShift, board.transform == boardBefore {
                    moveBoard(by: shift)
                }
                await use(output)
            }
            workerIsBusy = false
        }
    }

    /// Where the workers measure places from. Nil while ARKit has lost the anchor.
    private func placesOrigin(in frame: ARFrame) -> simd_float4x4? {
        // Until the page has an anchor, that's the room's origin.
        guard board.isPlaced else { return matrix_identity_float4x4 }
        // On paper the tracker moves the page itself. A surface has a fixed board.
        return board.anchorTransform(in: frame).map { mode == .paper ? $0 : $0 * board.transform }
    }

    /// Looks for the pen in every camera picture, so the mask keeps up with it.
    private func startPenLook(_ frame: ARFrame) {
        // With Apple's mask alone ours doesn't run at all, to compare the speed too.
        // A test clip still notes where Apple sees the hand.
        let onlyNotesPeople = maskLayers == .apple
        if onlyNotesPeople, recording != .testClip {
            penLook = nil
            return
        }
        guard masksHand, isPlaced, !penWorkerIsBusy,
              // A hot phone gets a rest.
              // Without a hand there's no pen, so a few looks are enough.
              frame.timestamp > lastPenFrame + (penLook?.people.contains(true) == false ? 0.09 : isHot ? 0.06 : 0),
              maskLayers == .ours || frame.segmentationBuffer != nil,
              let page = mode == .paper ? look.page : pictureOnSurface,
              let origin = placesOrigin(in: frame)
        else { return }
        lastPenFrame = frame.timestamp

        let input = PenWorker.Input(
            picture: frame.capturedImage,
            people: maskLayers == .ours ? nil : frame.segmentationBuffer,
            onlyNotesPeople: onlyNotesPeople,
            camera: CameraView(frame.camera, relativeTo: origin),
            time: frame.timestamp,
            page: page,
            isOnPaper: mode == .paper
        )
        let number = sceneNumber
        let layers = maskLayers
        penWorkerIsBusy = true
        Task {
            let output = await penWorker.look(input)
            if number == sceneNumber, masksHand, maskLayers == layers {
                let wasCorrected = penLook?.correctedHand != nil
                penLook = output
                if wasCorrected != (output?.correctedHand != nil) {
                    updateAppleMask()
                    log(wasCorrected ? "Apple's hand is right again" : "Apple's hand covers bare paper, ours is used")
                }
                updateHandMask()
                showHands()
            }
            penWorkerIsBusy = false
        }
    }

    /// Puts the picture back in its place on the surface.
    private func moveBoard(by shift: Shift) {
        let middle = PicturePose(
            center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1)
        )
        board.transform = board.transform * simd_float4x4(shift.applied(to: middle))
        if shift.size > 0.005 {
            log("the surface's details moved the picture back by \(centimetres(shift.size, digits: 1)) cm")
        }
    }

    private func nextJob() -> PageWorker.Input.Job? {
        switch mode {
        case .paper where isFindingPage:
            return .find(on: findSurface()?.pose)
        case .paper where look.page != nil:
            return .follow(table: look.isMeasured ? nil : measuredTable())
        case .surface where isPlaced:
            return .watchWall(watchedWall)
        default:
            return nil
        }
    }

    /// The table that ARKit has measured under the page, seen from the page's anchor.
    private func measuredTable() -> PicturePose? {
        guard let frame = arView.session.currentFrame, let page = look.page,
              let origin = placesOrigin(in: frame) else { return nil }
        let inRoom = origin * simd_float4x4(page.pose)
        guard let table = surfaceFinder.measuredTable(behind: inRoom.position, seenFrom: frame.camera.transform.position)
        else { return nil }
        let pose = origin.inverse * table
        return PicturePose(center: pose.position, right: pose.xAxis, up: -pose.zAxis, normal: pose.yAxis)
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

    /// The picture's own place on the surface, with a bit around it. The pen is
    /// looked for there, so its squares are as small as possible.
    private var pictureOnSurface: Page {
        let size = pictureSize
        let cosine = cos(layout.rotation), sine = sin(layout.rotation)
        return Page(
            pose: PicturePose(
                center: Vector(layout.right, layout.up, 0),
                right: Vector(cosine, sine, 0),
                up: Vector(-sine, cosine, 0),
                normal: Vector(0, 0, 1)
            ),
            width: size.width * 1.1, height: size.height * 1.1
        )
    }

    private func use(_ workerLook: PageWorker.Output) async {
        let old = look
        var newLook = workerLook
        // A blurred picture or two is no reason to say that the page is covered.
        if newLook.status == .holding, old.status == .following,
           Date().timeIntervalSinceReferenceDate - lastFollowed < 0.6 {
            newLook.status = .following
        } else if newLook.status == .following {
            lastFollowed = Date().timeIntervalSinceReferenceDate
        }
        guard let page = newLook.page else {
            look = newLook
            publishLook()
            updateHandMask()
            showHands()
            return
        }

        if !board.isPlaced {
            let number = sceneNumber
            board.place(at: page.pose)
            glide.reset()
            await pageWorker.makePageTheOrigin()
            guard number == sceneNumber else { return } // Cleared in the meantime.
            look = newLook
            publishLook()
            didPlace()
            startScan(page)
            log("page found, \(pageSizeText(page)), \(Int(newLook.milliseconds)) ms")
            return
        }

        look = newLook
        publishLook()
        showHands()
        if showsDeveloperMarks {
            board.edgeMarks.update(page: page, sides: newLook.sides)
        }
        if let oldPage = old.page, abs(page.width / oldPage.width - 1) > 0.1 {
            // Laid on another table height. On the screen it's in the same place.
            glide.reset()
            log("page laid on the measured table, \(pageSizeText(page))")
        }
        if old.page?.width != page.width || old.page?.height != page.height || old.bend != newLook.bend {
            updatePicture()
        } else {
            updateHandMask()
        }
        updateScan(from: old.scan, page: page)
        logChanges(from: old, to: newLook, page: page)
    }

    /// Brings the picture closer to where the page is. Every frame does a part.
    private func glidePicture(_ frame: ARFrame) {
        guard mode == .paper, board.isPlaced, let page = look.page else { return }
        let reach = (page.width * page.width + page.height * page.height).squareRoot() / 2
        board.transform = simd_float4x4(glide.next(
            towards: page.pose, reach: reach, time: frame.timestamp, speed: look.speed, seen: look.time
        ))
    }

    private func showHands() {
        if showsDeveloperMarks {
            handOverlay.show(hand: penLook?.correctedHand ?? penLook?.people ?? look.covered, pen: penLook?.penSquares)
        }
    }

    /// Shows the look on the screen right away if something important changed.
    /// The numbers in between follow four times a second, see `updateDetails`.
    private func publishLook() {
        let changed = look.status != pageLook.status
            || look.isMeasured != pageLook.isMeasured
            || look.viewCount != pageLook.viewCount
            || look.scan.doneZones != pageLook.scan.doneZones
            || look.scan.current != pageLook.scan.current
            || (look.page == nil) != (pageLook.page == nil)
        if changed {
            pageLook = look
        }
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
        if look.bend.folds.count != old.bend.folds.count {
            let corners = ["upper left", "upper right", "lower right", "lower left"]
            log(look.bend.folds.isEmpty ? "corner lies flat again"
                : "folded corner: " + look.bend.folds.map { corners[$0.corner] }.joined(separator: ", "))
        }
        if look.bend.isBent != old.bend.isBent {
            log(look.bend.isBent ? "edge lifted" : "edge lies flat again")
        }
    }

    private func changeHandMask() {
        restartHandMask()
        log("hand mask \(masksHand ? "on" : "off")")
    }

    private func restartHandMask() {
        look.covered = nil
        look.people = nil
        penLook = nil
        updateAppleMask()
        updateHandMask()
        Task {
            await pageWorker.resetHandMask()
            await penWorker.reset()
        }
    }

    /// Smaller patches are noise. Even the tip of a pen covers more of a page.
    private static let smallestHand: Float = 0.004

    private func updateHandMask() {
        if Self.canFindPeople || maskLayers == .ours {
            // On a surface, the pen's place is measured from the picture itself.
            let place = mode == .paper ? layout : PictureLayout()
            var mask: MaskPicture?
            if masksHand, maskLayers != .apple, let penLook {
                if let hand = penLook.correctedHand {
                    let covered = zip(hand, penLook.penSquares).map { $0 || $1 }
                    mask = MaskPicture(
                        isCovered: covered, pageWidth: penLook.page.width, pageHeight: penLook.page.height,
                        layout: place, pictureSize: pictureSize
                    )
                } else if penLook.cover.contains(where: { $0 > 0 }) {
                    mask = MaskPicture(
                        cover: penLook.cover, shift: penLook.coverShift,
                        pageWidth: penLook.page.width, pageHeight: penLook.page.height,
                        layout: place, pictureSize: pictureSize
                    )
                }
            }
            board.picture.applyMask(mask)
            return
        }
        guard masksHand, let covered = look.covered, look.coveredShare > Self.smallestHand else {
            board.picture.applyMask(nil)
            return
        }
        let watched = look.page ?? watchedWall
        // A watched part of a wall is centred on the picture already.
        var placeOnWatched = layout
        if mode == .surface {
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
        let status = session.currentFrame?.worldMappingStatus ?? .notAvailable
        guard status == .mapped || status == .extending else {
            Feedback.problem()
            show(notice: "ARKit doesn't know the room well enough yet. Move the phone along the surface a little, then save.")
            return
        }
        isSavingWall = true
        Task {
            defer { isSavingWall = false }
            do {
                let map = try await session.currentWorldMap()
                guard map.anchors.contains(where: { $0.identifier == board.anchor?.identifier }) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let wall = SavedWall(
                    map: map,
                    anchorID: board.anchor?.identifier ?? UUID(),
                    picture: picture,
                    layout: layout,
                    filter: filter,
                    opacity: opacity,
                    showsGrid: showsGrid,
                    board: board.transform
                )
                // Writing a large map takes a moment, so it's done in the background.
                try await Task.detached { try wall.save() }.value
                wallSavedAt = SavedWall.savedAt
                Feedback.success()
                show(notice: "Surface saved. Open saved puts this picture back in the same place, also another day.")
                log("surface saved, map \(status.summary)")
            } catch {
                Feedback.problem()
                show(notice: "Couldn't save. Look around the room a little more, then try again.")
                log("surface not saved: \(error.localizedDescription)")
            }
        }
    }

    func openSavedWall() {
        do {
            guard let wall = try SavedWall.open() else { throw CocoaError(.fileReadCorruptFile) }

            mode = .surface
            clearScene()
            picture = wall.picture
            layout = wall.layout
            opacity = wall.opacity
            filter = wall.filter
            showsGrid = wall.showsGrid
            preparePicture()
            wallToOpen = (wall, after: arView.session.currentFrame?.timestamp ?? 0)
            isOpeningWall = true
            runCamera(options: [.resetTracking, .removeExistingAnchors])
            log("opening the saved surface")
        } catch {
            Feedback.problem()
            show(notice: "The saved surface couldn't be opened.")
            log("surface not opened: \(error.localizedDescription)")
        }
    }

    /// Hangs the picture back up as soon as ARKit recognizes the room.
    private func finishOpeningWall(_ frame: ARFrame) {
        guard let (wall, openedAt) = wallToOpen, frame.timestamp > openedAt + 0.5,
              case .normal = frame.camera.trackingState,
              let anchor = frame.anchors.first(where: { $0.identifier == wall.anchorID })
        else { return }

        board.attach(to: anchor, transform: wall.board)
        wallToOpen = nil
        isOpeningWall = false
        didPlace()
        Feedback.success()
        show(notice: "Surface found. Your picture is back in its place.")
        log("saved surface found again")
    }

    // MARK: - Recording

    /// Starts this kind of recording, or stops it if it's running.
    func toggleRecording(_ kind: VideoRecorder.Kind) {
        if recording == nil {
            finishedRecordings = [] // They stay on the phone, see RecordingKeeper.
            startRecording(kind)
        } else if recording == kind {
            stopRecording()
        }
    }

    private func startRecording(_ kind: VideoRecorder.Kind) {
        recorder = VideoRecorder(kind)
        recording = kind
        lastRecordedPicture = 0
        recordingStart = nil

        switch kind {
        case .timeLapse:
            show(notice: "Recording a time-lapse. 1 minute of drawing becomes 6 seconds.")
            log("time-lapse started")
        case .testClip:
            roomNotes = RoomNotes()
            testClip = TestClip(device: deviceText, picture: pictureText, startInReport: elapsedTime)
            show(notice: "Recording a test clip. It stops after \(Int(TestClip.longest)) seconds.")
            log("test clip started")
        }
    }

    /// iOS stops the camera and video recording when the app is left.
    func appWasLeft() {
        clipWasCutOff = recording == .testClip
        stopRecording()
        keepReport(isLast: true)
    }

    /// What happens right after coming back is worth seeing, so a test clip
    /// that was cut off gets a second part.
    func appCameBack() {
        guard clipWasCutOff else { return }
        clipWasCutOff = false
        startRecording(.testClip)
        show(notice: "Recording part two of the test clip.")
    }

    func stopRecording() {
        guard let kind = recording, let recorder else { return }
        var clip = testClip
        recording = nil
        self.recorder = nil
        testClip = nil

        let name = kind == .timeLapse ? "time-lapse" : "test clip"
        let backgroundTime = UIApplication.shared.beginBackgroundTask()
        Task {
            if let video = await recorder.finish() {
                log("\(name) finished")
                clip?.report = reportText()
                do {
                    try clip?.save(into: video)
                } catch {
                    log("the clip has no data: \(error.localizedDescription)")
                }
                finishedRecordings.append(FinishedRecording(kind: kind, file: recordingKeeper.keep(video)))
            } else {
                show(notice: "The \(name) couldn't be saved.")
                log("\(name) failed")
            }
            UIApplication.shared.endBackgroundTask(backgroundTime)
        }
    }

    /// Deletes the latest recording from the app.
    func discardRecording() {
        for finished in finishedRecordings {
            try? FileManager.default.removeItem(at: finished.file)
        }
        finishedRecordings = []
    }

    private func record(_ frame: ARFrame) {
        guard let recorder, let kind = recording, !recorderIsBusy,
              frame.timestamp >= lastRecordedPicture + kind.interval - 0.012
        else { return }
        lastRecordedPicture = frame.timestamp

        let start = recordingStart ?? frame.timestamp
        recordingStart = start
        let time = frame.timestamp - start
        if kind == .testClip, time > TestClip.longest {
            stopRecording()
            return
        }

        let image = frame.capturedImage
        if testClip != nil {
            roomNotes.write(frame, known: roomMap.knownPoints, at: time, into: &testClip!)
        }
        let knowledge = kind == .testClip ? clipPicture(of: frame, time: time) : nil
        recorderIsBusy = true
        Task {
            let answer = await recorder.add(image, at: frame.timestamp)
            recorderIsBusy = false
            guard recorder === self.recorder else { return }
            switch answer {
            case .added: knowledge.map { testClip?.pictures.append($0) }
            case .skipped: break
            case .failed: stopRecording()
            }
        }
    }

    private func clipPicture(of frame: ARFrame, time: TimeInterval) -> TestClip.Picture {
        let lens = frame.camera.intrinsics
        return TestClip.Picture(
            time: time,
            tracking: frame.camera.trackingState.summary,
            camera: frame.camera.transform.numbers,
            lens: [lens.columns.0.x, lens.columns.1.y, lens.columns.2.x, lens.columns.2.y],
            anchor: board.anchorTransform(in: frame)?.numbers,
            board: board.isPlaced ? board.transform.numbers : nil,
            page: look.page.map { [$0.width, $0.height] },
            pageStatus: mode == .paper ? look.status.rawValue : nil,
            handShare: look.handShare,
            pictureState: pictureState(in: frame),
            people: penLook.map { TestClip.packed($0.people) },
            area: penLook.map { TestClip.numbers(for: $0.page) },
            pen: penLook?.pen.map { [$0.tip.x, $0.tip.y, $0.end.x, $0.end.y, $0.halfWidth] },
            masks: masksHand ? maskLayers.rawValue.lowercased() : "off",
            peopleTime: penLook.map { time + $0.time - frame.timestamp },
            cover: penLook.map { TestClip.packed($0.cover.map { $0 > 0.4 }) }
        )
    }

    // MARK: - Measuring drift

    /// Remembers a real detail under the crosshair and puts a green dot on it.
    func markSpot() {
        guard let spot = spot(at: surfaceFinder.crosshair) else { return }

        board.showSpot(spot, radius: mode == .surface ? 0.002 : 0.0008)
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
        board.showSpot(spot, radius: mode == .surface ? 0.002 : 0.0008)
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
                lastRestless = 0
            }
            // Before placing, the crosshair must react quickly. Later it hardly matters.
            if elapsedTime >= lastStatus + (isPlaced ? 0.5 : 0.1) {
                lastStatus = elapsedTime
                updateStatus()
            }
            if let frame = arView.session.currentFrame, frame.timestamp != lastWatchedFrame {
                lastWatchedFrame = frame.timestamp
                startLook(frame)
                startPenLook(frame)
                glidePicture(frame)
                record(frame)
                updateHandOverlay(frame)
                updateScanPhone(frame)
                if isOpeningWall {
                    finishOpeningWall(frame)
                }
                if elapsedTime >= lastDetails + 0.25 {
                    lastDetails = elapsedTime
                    improveGuessedWall(frame)
                    updateDetails(frame)
                }
                if elapsedTime >= lastSample + 1 {
                    lastSample = elapsedTime
                    report.add(sample(of: frame))
                    keepReport()
                }
            }
            try? await Task.sleep(for: .milliseconds(12))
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

        recoverRoom()
        updateTip()

        let newTarget = findSurface()?.quality ?? .nothing
        if newTarget != target {
            target = newTarget
        }
    }

    private func updateTip() {
        if isPlaced, let frame = arView.session.currentFrame, let pose = board.pose(in: frame) {
            let cameraPosition = frame.camera.transform.position
            coach.update(Coach.Situation(
                isOnPaper: mode == .paper,
                light: frame.lightEstimate.map { Float($0.ambientIntensity) },
                angle: pose.viewingAngle(from: cameraPosition),
                distance: length(cameraPosition - pose.center),
                isHot: isHot
            ))
        } else {
            coach.reset()
        }
        if coach.tip != tip {
            tip = coach.tip
        }
    }

    /// Whether the picture can be seen, and if not, why. For the report.
    private func pictureState(in frame: ARFrame) -> String {
        guard isPlaced else { return "not placed" }
        guard board.picture.entity.isEnabled else { return "hidden" }
        guard let pose = board.pose(in: frame) else { return "no anchor" }
        guard board.picture.isReady else { return "not ready" }

        let toCamera = frame.camera.transform.position - pose.center
        guard toCamera.x.isFinite, pose.up.x.isFinite else { return "lost its place" }
        guard dot(toCamera, pose.normal) > 0 else { return "seen from behind" }

        let hidden = board.picture.hiddenShare
        return hidden > 0 ? String(format: "mask hides %.0f%%", hidden * 100) : "shows"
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
        sample.processor = ProcessorLoad.now
        sample.covered = look.covered == nil && look.people == nil ? nil : look.handShare
        if mode == .surface, isPlaced {
            sample.wall = TestReport.WallSample(
                matches: look.wallMatches, details: look.wallDetails, shift: look.shift
            )
        }
        sample.pictureState = isPlaced ? pictureState(in: frame) : nil
        if mode == .paper, look.page != nil {
            sample.page = TestReport.PageSample(
                status: look.status.rawValue,
                edgesVisible: look.edgesVisible,
                shift: look.shift,
                mismatch: look.mismatch,
                milliseconds: look.milliseconds
            )
        }
        return sample
    }

    private func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { notice = nil }
        }
    }

    // MARK: - Developer view

    private func updateDeveloperMarks() {
        arView.debugOptions = showsDeveloperMarks ? [.showFeaturePoints] : []
        board.edgeMarks.entity.isEnabled = showsDeveloperMarks && mode == .paper && isPlaced
    }

    /// Keeps the red mask on the page while the phone moves.
    private func updateHandOverlay(_ frame: ARFrame) {
        guard showsDeveloperMarks, isPlaced, look.people != nil || look.covered != nil,
              let pose = board.pose(in: frame)
        else {
            handOverlay.place(at: nil)
            return
        }
        // On paper the board's middle is the page's.
        let watched = look.page ?? (findsPeople ? pictureOnSurface : watchedWall)
        let place = look.page == nil ? watched.pose : PicturePose(
            center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1)
        )
        func inRoom(_ direction: Vector) -> Vector { pose.right * direction.x + pose.up * direction.y }
        let onScreen = Page(
            pose: PicturePose(
                center: pose.center + inRoom(place.center),
                right: inRoom(place.right), up: inRoom(place.up), normal: pose.normal
            ),
            width: watched.width, height: watched.height
        )
        let camera = CameraView(frame.camera)
        let isInFront = onScreen.corners.allSatisfy { dot($0 - camera.position, camera.forward) > 0.02 }
        let corners = onScreen.corners.compactMap { arView.project($0) }
        handOverlay.place(at: isInFront && corners.count == 4 ? corners : nil)
    }

    private func updateDetails(_ frame: ARFrame) {
        let cameraPosition = frame.camera.transform.position
        roomMap.add(frame.rawFeaturePoints, camera: cameraPosition, at: elapsedTime)
        guard showsDeveloperMarks else { return }

        pageLook = look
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
            graph: report.recentMovement(seconds: 30),
            pictureState: pictureState(in: frame)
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

    /// Reports from before the last start, the newest first.
    var earlierReports: [ReportKeeper.Saved] { reportKeeper.earlier }

    /// The last few recordings, the newest first.
    var keptRecordings: [RecordingKeeper.Saved] { recordingKeeper.saved }

    /// Saves the report every few seconds, so that nothing is lost when the app
    /// is closed.
    private func keepReport(isLast: Bool = false) {
        let (report, points, path) = (report, roomMap.points, roomMap.path)
        let (device, picture) = (deviceText, pictureText)
        reportKeeper.keep(startedAt: startTime, length: elapsedTime, isLast: isLast) {
            report.data(device: device, picture: picture, roomPoints: points, phonePath: path)
        }
    }

    /// Writes everything that was recorded to a file and returns its place.
    func saveData() -> URL? {
        let data = report.data(
            device: deviceText,
            picture: pictureText,
            roomPoints: roomMap.points,
            phonePath: roomMap.path
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ar-vision-report.json")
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
            "\(picture.name) as \(filter.style.rawValue.lowercased())\(showsGrid && hasPhoto ? " with grid" : "")",
            "\(centimetres(size.width)) x \(centimetres(size.height)) cm",
            "hand mask \(masksHand ? maskLayers.rawValue.lowercased() : "off"), changed \(board.picture.maskChanges) times"
                + (penLook.map { String(format: ", %.0f ms", $0.milliseconds) } ?? ""),
        ]
        if let page = look.page {
            parts.append("page \(pageSizeText(page)) \(look.isMeasured ? "measured" : "estimated")")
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

private extension PenWorker.Output {
    /// The squares that the pen hides.
    var penSquares: [Bool] { cover.map { $0 > 0.4 } }
}
