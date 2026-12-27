import ARKit

/// Runs the page finding away from the main thread, so the camera view stays smooth.
actor PageWorker {
    /// One camera picture with the camera's place at that moment.
    struct Input: @unchecked Sendable {
        var picture: CVPixelBuffer
        var camera: CameraView
        /// The surface that the paper lies on. Needed until a page is found.
        var surface: PicturePose?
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
        var milliseconds: Double = 0
    }

    private let detector = PageDetector()
    private var tracker = PageTracker()
    private var looksSinceSearch = 0

    /// While a page is followed, a fresh search is done once in this many looks.
    private let looksBetweenSearches = 5

    func reset() {
        tracker = PageTracker()
    }

    /// From now on, places are given relative to the page as it was found.
    func makePageTheOrigin() {
        tracker.makePageTheOrigin()
    }

    func look(_ input: Input) -> Output {
        let start = Date()
        withGrayImage(of: input.picture) { image in
            if tracker.page == nil {
                findPage(input, image)
            } else {
                followPage(input, image)
            }
        }
        return Output(
            page: tracker.page,
            status: tracker.status,
            sides: tracker.sides,
            mismatch: tracker.mismatch,
            shift: tracker.lastShift,
            isMeasured: tracker.isMeasured,
            viewCount: tracker.viewCount,
            milliseconds: Date().timeIntervalSince(start) * 1000
        )
    }

    private func findPage(_ input: Input, _ image: GrayImage) {
        guard let surface = input.surface else { return }

        for corners in detector.findCorners(in: input.picture) {
            if let rough = Page(cornerPixels: corners, camera: input.camera, surface: surface),
               tracker.start(with: rough, image: image, camera: input.camera) {
                return
            }
        }
    }

    private func followPage(_ input: Input, _ image: GrayImage) {
        tracker.follow(image: image, camera: input.camera)

        looksSinceSearch += 1
        guard looksSinceSearch >= looksBetweenSearches, let page = tracker.page else { return }
        looksSinceSearch = 0

        for corners in detector.findCorners(in: input.picture) {
            if let rough = Page(cornerPixels: corners, camera: input.camera, surface: page.pose) {
                tracker.check(rough, image: image, camera: input.camera)
                return
            }
        }
    }

    /// Gives access to the brightness part of the camera's picture.
    private func withGrayImage(of picture: CVPixelBuffer, action: (GrayImage) -> Void) {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddressOfPlane(picture, 0) else { return }

        action(GrayImage(
            pixels: UnsafePointer(address.assumingMemoryBound(to: UInt8.self)),
            width: CVPixelBufferGetWidthOfPlane(picture, 0),
            height: CVPixelBufferGetHeightOfPlane(picture, 0),
            bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        ))
    }
}
