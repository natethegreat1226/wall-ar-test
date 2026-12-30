// Checks the parts that need Apple's own libraries, on a Mac without a camera:
// how the picture and the hand mask are drawn, and finding a page with Vision.
// The build runs it (see Tests/Mac/run.sh).

import AVFoundation
import CoreVideo
import Foundation
import Metal
import RealityKit

var failures = 0

func check(_ passed: Bool, _ name: String) {
    print(passed ? "ok    \(name)" : "FAIL  \(name)")
    if !passed { failures += 1 }
}

// MARK: - Drawing the picture

/// Draws a scene into memory, so that its colours can be measured.
@MainActor
final class Studio {
    private let size = 200
    private let renderer: RealityRenderer
    private let texture: MTLTexture

    init(showing entity: Entity) throws {
        renderer = try RealityRenderer()
        let camera = PerspectiveCamera()
        camera.position = [0, 0, 1]
        camera.camera.fieldOfViewInDegrees = 53.13 // One metre is as high as the picture.
        renderer.entities.append(entity)
        renderer.entities.append(camera)
        renderer.activeCamera = camera
        renderer.cameraSettings.colorBackground = .color(CGColor(red: 0, green: 0, blue: 1, alpha: 1))

        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: size, height: size, mipmapped: false
        )
        description.usage = [.renderTarget, .shaderRead]
        description.storageMode = .shared
        texture = MTLCreateSystemDefaultDevice()!.makeTexture(descriptor: description)!
    }

    /// Red, green and blue at a place between 0 and 1, from the top left.
    func color(x: Double, y: Double) throws -> SIMD3<Int> {
        for _ in 0..<3 {
            var isDone = false
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
            try renderer.updateAndRender(deltaTime: 0.1, cameraOutput: output, onComplete: { _ in
                DispatchQueue.main.async { isDone = true }
            })
            let limit = Date().addingTimeInterval(5)
            while !isDone && Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let region = MTLRegionMake2D(Int(x * Double(size)), Int(y * Double(size)), 1, 1)
        texture.getBytes(&pixel, bytesPerRow: size * 4, from: region, mipmapLevel: 0)
        return SIMD3(Int(pixel[2]), Int(pixel[1]), Int(pixel[0]))
    }
}

/// The left half is solid red. The right half is see-through.
func halfRedImage() -> CGImage {
    let context = CGContext(
        data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 128, height: 256))
    return context.makeImage()!
}

func solidRedImage() -> CGImage {
    let context = CGContext(
        data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    return context.makeImage()!
}

/// Only the upper left quarter is red, so a turned or mirrored picture is noticed.
func quarterRedImage() -> CGImage {
    let context = CGContext(
        data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 128, width: 128, height: 128))
    return context.makeImage()!
}

/// Covers the upper or the lower half of the page.
func halfMask(coversTop: Bool) -> MaskPicture {
    MaskPicture(
        isCovered: (0..<HandMask.rows * HandMask.columns).map {
            ($0 / HandMask.columns < HandMask.rows / 2) == coversTop
        },
        pageWidth: 0.8, pageHeight: 0.8,
        layout: PictureLayout(), pictureSize: (0.8, 0.8)
    )
}

@MainActor
func testDrawing() throws {
    let picture = PictureEntity()
    picture.show(halfRedImage(), size: [0.8, 0.8], opacity: 1)
    let studio = try Studio(showing: picture.entity)

    let solid = try studio.color(x: 0.3, y: 0.3)
    check(solid.x > 180 && solid.z < 90, "draw: the solid part shows, \(solid)")
    let clear = try studio.color(x: 0.7, y: 0.3)
    check(clear.x < 60 && clear.z > 180, "draw: the see-through part is see-through, \(clear)")

    picture.show(halfRedImage(), size: [0.8, 0.8], opacity: 0.5)
    let half = try studio.color(x: 0.3, y: 0.3)
    check(half.x > 60 && half.z > 60, "draw: opacity mixes with the background, \(half)")

    picture.show(halfRedImage(), size: [0.8, 0.8], opacity: 1)
    picture.applyMask(halfMask(coversTop: true))
    let top = try studio.color(x: 0.3, y: 0.3)
    let bottom = try studio.color(x: 0.3, y: 0.7)
    check(top.x < 60 && top.z > 180, "mask: the covered part is hidden, \(top)")
    check(bottom.x > 180 && bottom.z < 90, "mask: the rest shows, \(bottom)")
    let clearBottom = try studio.color(x: 0.7, y: 0.7)
    check(clearBottom.x < 60 && clearBottom.z > 180, "mask: see-through parts stay see-through, \(clearBottom)")

    picture.applyMask(halfMask(coversTop: false))
    let newTop = try studio.color(x: 0.3, y: 0.3)
    let newBottom = try studio.color(x: 0.3, y: 0.7)
    check(newTop.x > 180 && newBottom.x < 60, "mask: a new mask replaces the old one, \(newTop) \(newBottom)")

    picture.applyMask(nil)
    let restored = try studio.color(x: 0.3, y: 0.7)
    check(restored.x > 180, "mask: removing it shows everything again, \(restored)")

    // The page's edges cut the picture off at the left and above.
    let quarter = quarterRedImage()
    let part: [SIMD2<Float>] = [[-0.2, -0.4], [0.4, -0.4], [0.4, 0.2], [-0.2, 0.2]]
    for isCropped in [false, true] {
        let name = isCropped ? "crop" : "whole"
        picture.show(quarter, size: [0.8, 0.8], shape: isCropped ? PictureShape(part) : nil, opacity: 1)
        let red = try studio.color(x: 0.4, y: 0.4)
        check(red.x > 180 && red.z < 90, "\(name): the red quarter is in its place, \(red)")
        let below = try studio.color(x: 0.4, y: 0.6)
        let right = try studio.color(x: 0.6, y: 0.4)
        check(below.x < 60 && right.x < 60, "\(name): not turned or mirrored, \(below) \(right)")
        let left = try studio.color(x: 0.15, y: 0.4)
        let above = try studio.color(x: 0.4, y: 0.2)
        check((left.x < 60) == isCropped && (above.x < 60) == isCropped, "\(name): the edges, \(left) \(above)")
        picture.applyMask(halfMask(coversTop: true))
        let hidden = try studio.color(x: 0.4, y: 0.4)
        check(hidden.x < 60, "\(name): the hand mask still fits, \(hidden)")
        picture.applyMask(nil)
    }
    // The lower right corner of the paper is folded over: nothing shows there.
    let fold = PageBend(folds: [PageBend.Fold(corner: 2, alongNext: 0.3, alongPrevious: 0.3)])
    let layout = PictureLayout()
    let folded = layout.shapeOnPage(width: 0.8, height: 0.8, pictureSize: (0.8, 0.8), bend: fold)
    picture.show(solidRedImage(), size: [0.8, 0.8], shape: folded, opacity: 1)
    let corner = try studio.color(x: 0.85, y: 0.85)
    let flap = try studio.color(x: 0.63, y: 0.63)
    let middle = try studio.color(x: 0.45, y: 0.45)
    check(corner.x < 60 && flap.x < 60, "fold: the folded corner is cut out, \(corner) \(flap)")
    check(middle.x > 180, "fold: the rest shows, \(middle)")

    // The lower edge is lifted by 0.2, so the picture ends higher up.
    var offsets = [[Float]](repeating: [Float](repeating: 0, count: PageBend.places), count: 4)
    offsets[2] = offsets[2].map { _ in -0.2 }
    let lifted = layout.shapeOnPage(width: 0.8, height: 0.8, pictureSize: (0.8, 0.8), bend: PageBend(offsets: offsets))
    picture.show(quarter, size: [0.8, 0.8], shape: lifted, opacity: 1)
    let inside = try studio.color(x: 0.4, y: 0.35)
    let beyond = try studio.color(x: 0.4, y: 0.47)
    check(inside.x > 180 && beyond.x < 60, "lift: the picture bends with the paper, \(inside) \(beyond)")
    picture.show(halfRedImage(), size: [0.8, 0.8], opacity: 1)

    // A moving hand changes the mask with every camera picture.
    for i in 0..<1200 {
        picture.applyMask(i % 2 == 0 ? halfMask(coversTop: i % 4 == 0) : nil)
        if i % 400 == 399 {
            let color = try studio.color(x: 0.3, y: 0.3)
            check(color.x > 180, "mask: the picture shows after \(i + 1) changes, \(color)")
        }
    }
}

// MARK: - Finding a page

/// Puts a grey picture in the format of the iPhone's camera.
func cameraPicture(_ gray: [UInt8]) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(
        nil, imageWidth, imageHeight, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer
    )
    let picture = buffer!
    CVPixelBufferLockBaseAddress(picture, [])
    let brightness = CVPixelBufferGetBaseAddressOfPlane(picture, 0)!
    for row in 0..<imageHeight {
        gray.withUnsafeBytes {
            _ = memcpy(
                brightness + row * CVPixelBufferGetBytesPerRowOfPlane(picture, 0),
                $0.baseAddress! + row * imageWidth, imageWidth
            )
        }
    }
    memset(
        CVPixelBufferGetBaseAddressOfPlane(picture, 1)!, 128,
        CVPixelBufferGetBytesPerRowOfPlane(picture, 1) * imageHeight / 2
    )
    CVPixelBufferUnlockBaseAddress(picture, [])
    return picture
}

private func placeOfMovingPhone(_ step: Int) -> CameraView {
    camera(angleAround: Float(step) * 3, height: 0.45, distance: 0.3).onItsSide
}

func testFindingPage() async {
    let truth = pageOnDesk(turn: 8)
    let worker = PageWorker()
    let camera = camera(angleAround: 0, height: 0.45, distance: 0.3).onItsSide
    let desk = PicturePose(
        surfacePoint: .zero, surfaceNormal: Vector(0, 1, 0),
        cameraPosition: camera.position, cameraUp: camera.position * -1 + Vector(0, 0.6, 0)
    )
    let picture = cameraPicture(film(truth, camera))
    print("      Vision found \(PageDetector().findCorners(in: picture).count) shapes")

    let found = await worker.look(.init(
        picture: picture, camera: camera, time: 0, job: .find(on: desk), findsHands: true
    ))
    let distance = found.page.map { $0.largestCornerDistance(to: truth) * 1000 } ?? .infinity
    check(distance < 3, "page: found, \(distance) mm off, \(Int(found.milliseconds)) ms")

    let followed = await worker.look(.init(
        picture: picture, camera: camera, time: 0.1, job: .follow, findsHands: true
    ))
    check(followed.status == .following, "page: followed, \(Int(followed.milliseconds)) ms")
    check(followed.coveredShare < 0.01, "page: no hand where there is none")

    let handPicture = cameraPicture(film(truth, camera, handWidth: 0.08, handBrightness: 80))
    let covered = await worker.look(.init(
        picture: handPicture, camera: camera, time: 0.2, job: .follow, findsHands: true
    ))
    check(covered.coveredShare > 0.1, "page: the arm covers \(Int(covered.coveredShare * 100))%")
    check(covered.status == .following, "page: still followed under the arm")

    // In dim light, ARKit doesn't know the table yet. A phone on a stand only
    // sees how far away a sheet is if it has a standard size.
    var letter = truth
    (letter.width, letter.height) = (0.2159, 0.2794)
    let letterPicture = cameraPicture(film(letter, camera))
    let onStand = PageWorker()
    var guessed = PageWorker.Output()
    for time in [0, 1, 2] as [TimeInterval] {
        guessed = await onStand.look(.init(
            picture: letterPicture, camera: camera, time: time, job: .find(on: nil), findsHands: false
        ))
        if time == 0 { check(guessed.page == nil, "page: one look isn't enough without a table") }
    }
    let error = guessed.page.map { $0.largestCornerDistance(to: letter) * 1000 } ?? .infinity
    check(error < 5, "page: found without a table, on a stand, \(error) mm off")

    // A phone that moves finds sheets of any size.
    let moving = PageWorker()
    for step in 0..<12 where guessed.page == nil || step == 0 {
        let place = placeOfMovingPhone(step)
        guessed = await moving.look(.init(
            picture: cameraPicture(film(truth, place)), camera: place, time: Double(step) * 0.1,
            job: .find(on: nil), findsHands: false
        ))
    }
    let movingError = guessed.page.map { $0.largestCornerDistance(to: truth) * 1000 } ?? .infinity
    // Vision's corners are only good to a few pixels. The scan from four sides puts
    // a start that is 4% off right, about 2 cm here.
    check(movingError < 20, "page: found without a table, from a moving phone, \(movingError) mm off")
}

// MARK: - Recording

func testVideo() async {
    let nothing = await VideoRecorder(.timeLapse).finish()
    check(nothing == nil, "video: nothing recorded gives no video")

    // 45 pictures: 1.5 seconds as a time-lapse, 45 / 16 = 2.8 seconds as a clip.
    for (kind, length) in [(VideoRecorder.Kind.timeLapse, 1.5), (.testClip, 2.8)] {
        let recorder = VideoRecorder(kind)
        for i in 0..<45 {
            let picture = cameraPicture([UInt8](repeating: UInt8(i * 5), count: imageWidth * imageHeight))
            let answer = await recorder.add(picture, at: 100 + Double(i) / 16)
            if answer == .failed { check(false, "video: \(kind) picture \(i) was added") }
            try? await Task.sleep(for: .milliseconds(30))
        }
        guard let url = await recorder.finish() else { return check(false, "video: \(kind) finished") }

        let video = AVURLAsset(url: url)
        let seconds = (try? await video.load(.duration).seconds) ?? 0
        check(abs(seconds - length) < 0.4, "video: \(kind) lasts \(seconds) seconds")
        let track = try? await video.loadTracks(withMediaType: .video).first
        let transform = try? await track?.load(.preferredTransform)
        check(abs((transform?.b ?? 0) - 1) < 0.01, "video: \(kind) is upright")
    }
}

setvbuf(stdout, nil, _IONBF, 0) // Shows every result, also if something crashes later.

if CommandLine.arguments.contains("pages") {
    await testFindingPage()
    await testVideo()
}
if CommandLine.arguments.contains("drawing") {
    do {
        try testDrawing()
    } catch {
        check(false, "draw: \(error)")
    }
}
exit(failures == 0 ? 0 : 1)
