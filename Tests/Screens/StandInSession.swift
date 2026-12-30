import SwiftUI
import UIKit

// A stand-in for the real PictureSession, because ARKit doesn't run in the
// iPhone simulator. It shows a painted desk and made-up numbers, so that
// pictures of the real buttons and panels can be taken.

struct SurfaceFinder {
    enum Quality: String {
        case measured, guessed, extended, nothing
    }
}

@MainActor
final class PictureSession: ObservableObject {
    enum Mode: String, CaseIterable {
        case surface = "Surface"
        case paper = "Paper"
    }

    enum MaskLayers: String, CaseIterable {
        case both = "Both", apple = "Apple only", ours = "Ours only"
    }

    struct FinishedRecording {
        var kind: VideoRecorder.Kind
        var file: URL
    }

    @Published var trackingStatus = "Good"
    @Published var target = SurfaceFinder.Quality.measured
    @Published var isPlaced = true
    @Published var isFindingPage = false
    @Published var isOpeningWall = false
    @Published var pageLook = PageWorker.Output()
    @Published var isScanning = false
    let scanModel = ScanModel()
    @Published var isSpotMarked = false
    @Published var lastDrift: Float?
    @Published var cameraIsBlocked = false
    @Published var cannotFindRoom = false
    @Published var isPreparingPicture = false
    @Published var details = DeveloperDetails()
    @Published var wallSavedAt: Date? = Date(timeIntervalSince1970: 1_798_400_000)
    @Published var isSavingWall = false
    @Published var isOnTable = false
    @Published var notice: String?
    @Published var tip: String?
    @Published var recording: VideoRecorder.Kind?
    @Published var finishedRecordings: [FinishedRecording] = []
    @Published var showsGrid = false
    var hasPhoto = true
    @Published var mode = Mode.paper
    @Published var layout = PictureLayout()
    @Published var opacity: Float = 0.7
    @Published var filter = PictureFilter()
    @Published var masksHand = true
    @Published var maskLayers = MaskLayers.both
    @Published var zoom = ViewZoom()
    @Published var usesWideLens = false
    static let hasWideLens = ProcessInfo.processInfo.arguments.contains("lens")
    @Published var isLocked = false
    @Published var isHidden = false
    @Published var lightIsOn = false
    @Published var showsDeveloperMarks = false

    let cameraView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor(red: 0.45, green: 0.33, blue: 0.24, alpha: 1)
        let paper = UIView(frame: CGRect(x: 70, y: 160, width: 250, height: 310))
        paper.backgroundColor = UIColor(white: 0.93, alpha: 1)
        view.addSubview(paper)
        return view
    }()

    var earlierReports: [ReportKeeper.Saved] { [] }
    var keptRecordings: [RecordingKeeper.Saved] { [] }

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("shared") {
            finishedRecordings = [FinishedRecording(kind: .testClip, file: URL(fileURLWithPath: "/tmp/video.mp4"))]
        }
        if arguments.contains("recorded") {
            tip = "It's dark here. Turn on a lamp or the light at the right."
            finishedRecordings = [FinishedRecording(kind: .testClip, file: URL(fileURLWithPath: "/tmp/video.mp4"))]
        }
        if arguments.contains("start") {
            isPlaced = false
            hasPhoto = false
            return
        }
        if arguments.contains("surface") {
            mode = .surface
            isOnTable = arguments.contains("table")
            return
        }
        if arguments.contains("lens") { setZoom(2) }
        filter.style = arguments.contains("photo") ? .original : .outline
        let page = Page(
            pose: PicturePose(
                center: .zero, right: Vector(1, 0, 0), up: Vector(0, 0, -1), normal: Vector(0, 1, 0)
            ),
            width: 0.2159, height: 0.2794
        )
        pageLook.page = page
        pageLook.status = .following
        pageLook.isMeasured = true
        pageLook.covered = []
        pageLook.coveredShare = 0.12
        pageLook.milliseconds = 9
        if arguments.contains("scan") {
            isScanning = true
            pageLook.scan = PageScan.State(doneZones: [.front], current: nil)
            scanModel.phone = .init(around: -34, down: 48)
            if arguments.contains("holding") {
                pageLook.scan = PageScan.State(doneZones: [.front, .above], current: .left, progress: 0.6)
                scanModel.phone = .init(around: -80, down: 48)
            }
            scanModel.state = pageLook.scan
        }
        details = DeveloperDetails(
            points: (0..<400).map { i in
                let angle = Double(i) * 2.4
                let distance = 0.02 * Double(i).squareRoot()
                return Vector(Float(cos(angle) * distance), Float(i % 7) * 0.004, Float(sin(angle) * distance))
            },
            path: (0..<40).map { Vector(Float($0) * 0.005, 0.4, 0.2) },
            boardCorners: page.corners,
            pointsInView: 214, planes: 2, mapQuality: "good", temperature: "cool",
            distance: 0.43, angle: 38, correction: 0.0012,
            graph: (0..<30).map { 0.4 + 0.3 * sin(Float($0)) },
            pictureState: "mask hides 12%"
        )
    }

    func start() {}
    func startOver() {}
    func setZoom(_ scale: CGFloat) { zoom.show(.zero, scale: scale, screen: CGSize(width: 390, height: 800)) }
    func placeOnWall() {}
    func findPage() {}
    func fitToPage() {}
    func stopFindingPage() {}
    func skipScan() { isScanning = false }
    func use(_ picture: TestPicture) {}
    func markSpot() { isSpotMarked = true }
    func checkDrift() { lastDrift = 0.004 }
    func realign() {}
    func saveWall() {}
    func openSavedWall() {}
    func cancelOpening() {}
    func flag() {}
    func toggleRecording(_ kind: VideoRecorder.Kind) { recording = recording == nil ? kind : nil }
    func stopRecording() { recording = nil }
    func discardRecording() { finishedRecordings = [] }
    func appWasLeft() {}
    func appCameBack() {}
    func reportText() -> String { "" }
    func saveData() -> URL? { nil }

    func pageSizeText(_ page: Page) -> String { "21.6 x 27.9 cm (Letter)" }
}

@main
struct ScreensApp: App {
    private var panel: ContentView.Panel? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("adjust") { return .adjust }
        if arguments.contains("position") { return .position }
        if arguments.contains("developer") { return .developer }
        return nil
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                openPanel: panel,
                showsGuide: ProcessInfo.processInfo.arguments.contains("guide")
            )
        }
    }
}
