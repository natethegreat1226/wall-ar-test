import CoreVideo
import Foundation

/// Finds the pen in a hand, on iPhones with Apple's people detection.
///
/// It works beside PageWorker instead of in it, because the mask must keep up
/// with the pen, and looking for the page takes longer.
actor PenWorker {
    struct Input: @unchecked Sendable {
        var picture: CVPixelBuffer
        /// Where Apple's detection sees somebody. Nil when it's switched off: then
        /// our own mask finds the whole hand by its colour.
        var people: CVPixelBuffer?
        /// Only notes where Apple sees a hand, for a test clip.
        var onlyNotesPeople = false
        var camera: CameraView
        var time: TimeInterval
        /// The page, or the picture on a surface with a bit around it.
        var page: Page
        /// Places on a page are measured from the page, so they stay the same
        /// when the paper is moved. On a surface, the picture moves over it.
        var isOnPaper: Bool
    }

    struct Output: Sendable {
        /// The straight pen, measured from the middle of `page`. Only tells where
        /// the pen points.
        var pen: PenBar?
        /// How much of each square the pen hides, from 0 to 1. This is the mask.
        var cover: [Float]
        /// How far the pen has moved on by the time the mask is on the screen.
        var coverShift: SIMD2<Float>
        /// The squares of the page where Apple's detection sees a hand, or where
        /// something lies on it when that's switched off.
        var people: [Bool]
        /// The squares that must hide the picture while Apple's detection is
        /// wrong, the pen included. Nil when it's right.
        var correctedHand: [Bool]?
        var page: Page
        /// When the camera took the picture that this belongs to.
        var time: TimeInterval
        var milliseconds: Double
    }

    /// The time from the camera's picture until the mask is on the screen, about
    /// one picture and the time to find the pen.
    private static let delay: Float = 0.045

    private var finder = PenFinder()
    private var colorMask = ColorMask()
    private var lastPage: Page?

    func reset() {
        finder = PenFinder()
        colorMask = ColorMask()
        lastPage = nil
    }

    func look(_ input: Input) -> Output? {
        let start = Date()
        // After a move, every square has something else in it.
        if !input.isOnPaper, let lastPage, input.page.largestCornerDistance(to: lastPage) > 0.004 {
            finder = PenFinder()
            colorMask = ColorMask()
        }
        lastPage = input.page

        var people: [Bool]?
        guard let applePeople = input.people else {
            input.picture.withColorImage { image in
                colorMask.update(page: input.page, image: image, camera: input.camera, time: input.time)
                people = colorMask.isCovered
            }
            return people.map {
                Output(
                    pen: nil, cover: colorMask.cover, coverShift: .zero, people: $0, correctedHand: nil,
                    page: input.page, time: input.time, milliseconds: Date().timeIntervalSince(start) * 1000
                )
            }
        }
        input.picture.withColorImage { image in
            applePeople.withGrayImage { peopleImage in
                let seen = HandMask.squares(
                    on: input.page, coveredIn: peopleImage,
                    imageSize: Pixel(Float(image.gray.width), Float(image.gray.height)), camera: input.camera
                )
                people = seen
                if input.onlyNotesPeople { return }
                finder.update(page: input.page, image: image, camera: input.camera, people: seen, time: input.time)
            }
        }
        guard let people else { return nil }
        if input.onlyNotesPeople {
            return Output(
                pen: nil, cover: [Float](repeating: 0, count: people.count), coverShift: .zero, people: people,
                correctedHand: nil, page: input.page, time: input.time,
                milliseconds: Date().timeIntervalSince(start) * 1000
            )
        }
        return Output(
            pen: finder.pen(after: Self.delay), cover: finder.cover, coverShift: finder.coverShift(after: Self.delay),
            people: people, correctedHand: finder.correctedHand, page: input.page, time: input.time,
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
