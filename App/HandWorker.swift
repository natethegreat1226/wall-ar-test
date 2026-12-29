import CoreVideo
import Foundation

/// Finds the hand and its pen, on iPhones with Apple's people detection.
///
/// It works beside PageWorker instead of in it, because the mask must keep up
/// with the hand, and looking for the page takes longer.
actor HandWorker {
    struct Input: @unchecked Sendable {
        var picture: CVPixelBuffer
        /// Where Apple's detection sees somebody.
        var people: CVPixelBuffer
        var camera: CameraView
        var time: TimeInterval
        /// The page, or the watched part of a surface.
        var page: Page
        /// Places on a page are measured from the page, so they stay the same
        /// when the paper is moved. On a surface, the watched part moves over it.
        var isOnPaper: Bool
    }

    struct Output: Sendable {
        /// The squares that hide the picture: the hand and the pen.
        var covered: [Bool]
        /// The part of them that Apple's detection didn't see.
        var added: [Bool]
        /// What Apple's detection saw, but is only a shadow.
        var shadow: [Bool]
        /// What Apple's detection saw, for test clips.
        var people: [Bool]
        var coveredShare: Float
        /// Where this is.
        var page: Page
        var milliseconds: Double
    }

    private var mask = HandAndPen()
    private var lastPage: Page?

    func reset() {
        mask = HandAndPen()
        lastPage = nil
    }

    func look(_ input: Input) -> Output? {
        let start = Date()
        // After a move, every square has something else in it.
        if !input.isOnPaper, let lastPage, input.page.largestCornerDistance(to: lastPage) > 0.004 {
            mask = HandAndPen()
        }
        lastPage = input.page

        var people: [Bool]?
        input.picture.withColorImage { image in
            input.people.withGrayImage { peopleImage in
                let seen = HandMask.squares(
                    on: input.page, coveredIn: peopleImage,
                    imageSize: Pixel(Float(image.gray.width), Float(image.gray.height)), camera: input.camera
                )
                mask.update(page: input.page, image: image, camera: input.camera, people: seen, time: input.time)
                people = seen
            }
        }
        guard let people else { return nil }
        return Output(
            covered: mask.isCovered, added: mask.isAdded, shadow: mask.isShadow, people: people,
            coveredShare: Float(mask.isCovered.lazy.filter { $0 }.count) / Float(mask.isCovered.count),
            page: input.page,
            milliseconds: Date().timeIntervalSince(start) * 1000
        )
    }
}

extension CVPixelBuffer {
    /// Gives access to the brightness and the colours of a camera picture.
    func withColorImage(_ action: (ColorImage) -> Void) {
        CVPixelBufferLockBaseAddress(self, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(self, .readOnly) }
        guard CVPixelBufferGetPlaneCount(self) == 2,
              let brightness = CVPixelBufferGetBaseAddressOfPlane(self, 0),
              let colors = CVPixelBufferGetBaseAddressOfPlane(self, 1)
        else { return }

        action(ColorImage(
            gray: GrayImage(
                pixels: UnsafePointer(brightness.assumingMemoryBound(to: UInt8.self)),
                width: CVPixelBufferGetWidthOfPlane(self, 0),
                height: CVPixelBufferGetHeightOfPlane(self, 0),
                bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(self, 0)
            ),
            colors: UnsafePointer(colors.assumingMemoryBound(to: UInt8.self)),
            colorBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(self, 1)
        ))
    }

    /// The same for a picture with one value per pixel.
    func withGrayImage(_ action: (GrayImage) -> Void) {
        CVPixelBufferLockBaseAddress(self, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(self, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(self) else { return }

        action(GrayImage(
            pixels: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)),
            width: CVPixelBufferGetWidth(self),
            height: CVPixelBufferGetHeight(self),
            bytesPerRow: CVPixelBufferGetBytesPerRow(self)
        ))
    }
}
