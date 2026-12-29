import CoreVideo
import Foundation

/// Runs the page finding and the hand mask away from the main thread, so the
/// camera view stays smooth.
actor PageWorker {
    /// One camera picture with the camera's place at that moment.
    struct Input: @unchecked Sendable {
        var picture: CVPixelBuffer
        var camera: CameraView
        var time: TimeInterval
        var job: Job
        /// Whether to look for hands with our own mask.
        var findsHands: Bool
        /// Where Apple's people detection sees somebody. Nil if it isn't needed.
        var people: CVPixelBuffer?

        enum Job {
            /// Find a sheet of paper on this table. Nil if ARKit doesn't know one yet.
            case find(on: PicturePose?)
            /// Follow the sheet that was found.
            case follow
            /// Check that the board is still in place on the wall, and look for
            /// hands in this part of it.
            case watchWall(Page)
        }
    }

    /// What the app needs to show.
    struct Output {
        var page: Page?
        var status = PageTracker.Status.searching
        var sides: [EdgeFinder.Side] = []
        var mismatch: Float = 0
        var shift: Float = 0
        var isMeasured = false
        var viewCount = 0
        var scan = PageScan.State()
        /// The squares that are covered. Nil when hands weren't looked for.
        var covered: [Bool]?
        var coveredShare: Float = 0
        /// The squares where Apple's detection sees a person. Nil when not asked.
        var people: [Bool]?
        /// How the board should move on the wall, if at all.
        var wallShift: Shift?
        /// How many details of the wall are known, and how many agree right now.
        var wallDetails = 0
        var wallMatches = 0
        var milliseconds: Double = 0
    }

    private let detector = PageDetector()
    private var tracker = PageTracker()
    private var tableGuess = TableGuess()
    private var wallTracker = WallTracker()
    private var handMask = HandMask()
    private var lastSearch: TimeInterval = 0
    /// Whether a hand was on the page in the last look.
    private var isTouched = false

    /// While a page is followed, a fresh search is done this often, in seconds.
    private let searchInterval: TimeInterval = 0.5

    func reset() {
        tracker = PageTracker()
        tableGuess = TableGuess()
        wallTracker = WallTracker()
        handMask = HandMask()
    }

    /// Forgets what the page or wall looked like, but not where it is.
    func resetHandMask() {
        handMask = HandMask()
    }

    /// Forgets the wall's details, because the board was moved.
    func resetWall() {
        wallTracker = WallTracker()
        handMask = HandMask()
    }

    /// From now on, places are given relative to the page as it was found.
    func makePageTheOrigin() {
        tracker.makePageTheOrigin()
    }

    func look(_ input: Input) -> Output {
        let start = Date()
        var output = Output()

        withImage(of: input.picture) { image in
            var watched: Page?
            switch input.job {
            case .find(let table):
                findPage(on: table, input, image.gray)
            case .follow:
                followPage(input, image.gray)
                watched = tracker.page
            case .watchWall(let wall):
                watched = wall
                output.wallShift = wallTracker.look(image: image.gray, camera: input.camera)
                output.wallDetails = wallTracker.provenCount
                output.wallMatches = wallTracker.matchCount
                output.shift = wallTracker.lastShift
            }

            if let people = input.people, let watched {
                output.people = findPeople(people, on: watched, imageSize: image.gray, camera: input.camera)
            }

            if input.findsHands, let watched {
                handMask.update(page: watched, image: image, camera: input.camera, time: input.time)
                output.covered = handMask.isCovered
                output.coveredShare = handMask.coveredShare
            }
        }

        output.page = tracker.page
        output.status = tracker.status
        output.sides = tracker.sides
        output.mismatch = tracker.mismatch
        if tracker.page != nil {
            output.shift = tracker.lastShift
        }
        output.isMeasured = tracker.isMeasured
        output.viewCount = tracker.scan.viewCount
        output.scan = tracker.scan.state
        // The smallest hand that isn't noise, about the tip of a pen.
        isTouched = output.handShare > 0.004
        output.milliseconds = Date().timeIntervalSince(start) * 1000
        return output
    }

    private func findPage(on table: PicturePose?, _ input: Input, _ image: GrayImage) {
        let sheets = detector.findCorners(in: input.picture)
        // In dim light, the paper can be seen long before ARKit knows the table.
        let guess = tableGuess.table(under: sheets, camera: input.camera, time: input.time)
        guard let table = table ?? guess else { return }
        for corners in sheets {
            if let rough = Page(cornerPixels: corners, camera: input.camera, surface: table),
               tracker.start(with: rough, image: image, camera: input.camera) {
                handMask = HandMask()
                return
            }
        }
    }

    private func followPage(_ input: Input, _ image: GrayImage) {
        tracker.follow(image: image, camera: input.camera, time: input.time, isTouched: isTouched)

        guard input.time - lastSearch >= searchInterval, let page = tracker.page else { return }
        lastSearch = input.time

        for corners in detector.findCorners(in: input.picture) {
            if let rough = Page(cornerPixels: corners, camera: input.camera, surface: page.pose),
               tracker.check(rough, image: image, camera: input.camera, time: input.time) {
                return
            }
        }
    }

    private func findPeople(
        _ people: CVPixelBuffer,
        on page: Page,
        imageSize image: GrayImage,
        camera: CameraView
    ) -> [Bool]? {
        CVPixelBufferLockBaseAddress(people, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(people, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(people) else { return nil }

        return HandMask.squares(
            on: page,
            coveredIn: GrayImage(
                pixels: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)),
                width: CVPixelBufferGetWidth(people),
                height: CVPixelBufferGetHeight(people),
                bytesPerRow: CVPixelBufferGetBytesPerRow(people)
            ),
            imageSize: Pixel(Float(image.width), Float(image.height)),
            camera: camera
        )
    }

    /// Gives access to the brightness and the colours of the camera's picture.
    private func withImage(of picture: CVPixelBuffer, action: (ColorImage) -> Void) {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard CVPixelBufferGetPlaneCount(picture) == 2,
              let brightness = CVPixelBufferGetBaseAddressOfPlane(picture, 0),
              let colors = CVPixelBufferGetBaseAddressOfPlane(picture, 1)
        else { return }

        action(ColorImage(
            gray: GrayImage(
                pixels: UnsafePointer(brightness.assumingMemoryBound(to: UInt8.self)),
                width: CVPixelBufferGetWidthOfPlane(picture, 0),
                height: CVPixelBufferGetHeightOfPlane(picture, 0),
                bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
            ),
            colors: UnsafePointer(colors.assumingMemoryBound(to: UInt8.self)),
            colorBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(picture, 1)
        ))
    }
}

extension PageWorker.Output {
    /// The share of the page where a hand is, however it was found.
    var handShare: Float {
        guard let people, !people.isEmpty else { return coveredShare }
        return coveredShare + Float(people.lazy.filter { $0 }.count) / Float(people.count)
    }

    /// The share of the page's edges that can be seen, from 0 to 1.
    var edgesVisible: Float {
        let places = sides.count * EdgeFinder.placesPerSide
        guard places > 0 else { return 0 }
        return Float(sides.map(\.points.count).reduce(0, +)) / Float(places)
    }
}
