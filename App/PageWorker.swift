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
        var findsHands: Bool

        enum Job {
            /// Find a sheet of paper on this surface.
            case find(on: PicturePose)
            /// Follow the sheet that was found.
            case follow
            /// Nothing to follow: a fixed part of a wall. Only hands matter.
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
        /// The squares that are covered. Nil when hands weren't looked for.
        var covered: [Bool]?
        var coveredShare: Float = 0
        var milliseconds: Double = 0
    }

    private let detector = PageDetector()
    private var tracker = PageTracker()
    private var handMask = HandMask()
    private var lastSearch: TimeInterval = 0

    /// While a page is followed, a fresh search is done this often, in seconds.
    private let searchInterval: TimeInterval = 0.5

    func reset() {
        tracker = PageTracker()
        handMask = HandMask()
    }

    /// Forgets what the page or wall looked like, but not where it is.
    func resetHandMask() {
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
            case .find(let surface):
                findPage(on: surface, input, image.gray)
            case .follow:
                followPage(input, image.gray)
                watched = tracker.page
            case .watchWall(let wall):
                watched = wall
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
        output.shift = tracker.lastShift
        output.isMeasured = tracker.isMeasured
        output.viewCount = tracker.viewCount
        output.milliseconds = Date().timeIntervalSince(start) * 1000
        return output
    }

    private func findPage(on surface: PicturePose, _ input: Input, _ image: GrayImage) {
        for corners in detector.findCorners(in: input.picture) {
            if let rough = Page(cornerPixels: corners, camera: input.camera, surface: surface),
               tracker.start(with: rough, image: image, camera: input.camera) {
                handMask = HandMask()
                return
            }
        }
    }

    private func followPage(_ input: Input, _ image: GrayImage) {
        tracker.follow(image: image, camera: input.camera, time: input.time)

        guard input.time - lastSearch >= searchInterval, let page = tracker.page else { return }
        lastSearch = input.time

        for corners in detector.findCorners(in: input.picture) {
            if let rough = Page(cornerPixels: corners, camera: input.camera, surface: page.pose),
               tracker.check(rough, image: image, camera: input.camera, time: input.time) {
                return
            }
        }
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
    /// The share of the page's edges that can be seen, from 0 to 1.
    var edgesVisible: Float {
        let places = sides.count * EdgeFinder.placesPerSide
        guard places > 0 else { return 0 }
        return Float(sides.map(\.points.count).reduce(0, +)) / Float(places)
    }
}
