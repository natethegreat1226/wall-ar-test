// Draws a page in a make-believe room, films it from different places, and
// checks that PageTracker finds it, measures it and follows it.
// Run from the repository folder:
//   swiftc -O App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,PageTracker}.swift Tests/Page/main.swift -o /tmp/page && /tmp/page

import Foundation

var failures = 0

func check(_ passed: Bool, _ name: String) {
    print(passed ? "ok    \(name)" : "FAIL  \(name)")
    if !passed { failures += 1 }
}

let imageWidth = 1920
let imageHeight = 1440

/// A phone looking at the middle of the desk.
func camera(angleAround: Float, height: Float, distance: Float) -> CameraView {
    let radians = Double(angleAround) * .pi / 180
    let position = Vector(distance * Float(sin(radians)), height, distance * Float(cos(radians)))
    let forward = normalized(-position)
    let right = normalized(cross(forward, Vector(0, 1, 0)))
    return CameraView(
        position: position, right: right, down: cross(forward, right), forward: forward,
        focalLength: Pixel(1450, 1450), opticalCenter: Pixel(960, 720)
    )
}

/// A page lying on the desk (height 0), turned by `turn` degrees.
func pageOnDesk(x: Float = 0, z: Float = 0, turn: Float = 0) -> Page {
    let radians = Double(turn) * .pi / 180
    let up = Vector(Float(sin(radians)), 0, -Float(cos(radians)))
    let normal = Vector(0, 1, 0)
    return Page(
        pose: PicturePose(center: Vector(x, 0, z), right: cross(up, normal), up: up, normal: normal),
        width: 0.216, height: 0.263
    )
}

/// A quick source of camera noise that is the same in every run.
struct Noise {
    private var state: UInt32 = 1

    mutating func next() -> Float {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Float((state >> 24) % 9) - 4
    }
}

var noise = Noise()

/// Films the page. `hand` is a strip that covers the page from the lower right.
func film(_ page: Page, _ camera: CameraView, handWidth: Float = 0) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: imageWidth * imageHeight)
    for y in 0..<imageHeight {
        for x in 0..<imageWidth {
            let direction = camera.direction(through: Pixel(Float(x), Float(y)))
            var brightness: Float = 40
            if let spot = page.pose.spot(alongRayFrom: camera.position, direction: direction) {
                // A wood-like desk, and paper with a few drawn lines.
                brightness = 85 + 12 * Float(sin(Double(spot.right * 160 + spot.up * 15)))
                if abs(spot.right) < page.width / 2, abs(spot.up) < page.height / 2 {
                    brightness = 205
                    let ringDistance = abs((spot.right * spot.right + spot.up * spot.up).squareRoot() - 0.06)
                    if ringDistance < 0.0008 { brightness = 60 }
                }
                // The arm runs from the lower right corner to the middle.
                let alongArm = (spot.right - spot.up) * 0.7071
                let acrossArm = (spot.right + spot.up) * 0.7071
                if handWidth > 0, alongArm > -0.02, abs(acrossArm) < handWidth / 2 { brightness = 150 }
            }
            brightness += noise.next()
            pixels[y * imageWidth + x] = UInt8(max(0, min(255, brightness)))
        }
    }
    return pixels
}

func withImage<T>(_ pixels: [UInt8], _ action: (GrayImage) -> T) -> T {
    pixels.withUnsafeBufferPointer {
        action(GrayImage(pixels: $0.baseAddress!, width: imageWidth, height: imageHeight, bytesPerRow: imageWidth))
    }
}

func millimetres(_ page: Page?, from truth: Page) -> Float {
    page.map { $0.largestCornerDistance(to: truth) * 1000 } ?? .infinity
}

// 1. Find it from rough corners. ARKit's desk is 6 mm too high on purpose.
let truth = pageOnDesk(turn: 8)
var tracker = PageTracker()
let firstCamera = camera(angleAround: 0, height: 0.45, distance: 0.3)
let wrongDesk = PicturePose(
    surfacePoint: Vector(0, 0.006, 0), surfaceNormal: Vector(0, 1, 0),
    cameraPosition: firstCamera.position, cameraUp: -firstCamera.down
)
let roughOffsets = [Pixel(12, -9), Pixel(-14, 8), Pixel(10, 11), Pixel(-8, -13)]
let roughCorners = Swift.zip(truth.corners, roughOffsets).map { firstCamera.pixel(of: $0)! + $1 }
// Start at another corner and go the other way, as a detector may do.
let rough = Page(cornerPixels: [2, 1, 0, 3].map { roughCorners[$0] }, camera: firstCamera, surface: wrongDesk)
check(rough != nil, "find: rough corners make a page")
let found = withImage(film(truth, firstCamera)) { tracker.start(with: rough!, image: $0, camera: firstCamera) }
check(found, "find: the edges are confirmed")
check(millimetres(tracker.page, from: truth) < 12, "find: \(millimetres(tracker.page, from: truth)) mm off, with the desk 6 mm too high")

// 2. Walk around it. The size and the desk's height must come out right.
for angle in stride(from: Float(0), through: 40, by: 4) {
    let view = camera(angleAround: angle, height: 0.45, distance: 0.3)
    withImage(film(truth, view)) { tracker.follow(image: $0, camera: view) }
}
check(tracker.isMeasured, "measure: done after \(tracker.viewCount) views")
let sizeError = max(abs(tracker.page!.width - 0.216), abs(tracker.page!.height - 0.263)) * 1000
check(sizeError < 0.5, "measure: size is \(sizeError) mm off")
check(millimetres(tracker.page, from: truth) < 1, "measure: corners are \(millimetres(tracker.page, from: truth)) mm off")

// 3. An arm covers a corner and two sides partly.
let still = camera(angleAround: 20, height: 0.45, distance: 0.3)
var worst: Float = 0
for _ in 0..<8 {
    withImage(film(truth, still, handWidth: 0.10)) { tracker.follow(image: $0, camera: still) }
    worst = max(worst, millimetres(tracker.page, from: truth))
}
check(worst < 1.5, "hand: at most \(worst) mm off while covered")

// 4. The paper is pushed 8 mm, which `follow` sees.
let pushed = pageOnDesk(x: 0.006, z: 0.005, turn: 9)
for _ in 0..<12 {
    withImage(film(pushed, still)) { tracker.follow(image: $0, camera: still) }
}
check(millimetres(tracker.page, from: pushed) < 1, "push: \(millimetres(tracker.page, from: pushed)) mm off after a small push")

// 5. The paper is moved 10 cm, which needs a fresh search.
let moved = pageOnDesk(x: -0.09, z: 0.04, turn: -12)
let movedCorners = Swift.zip(moved.corners, roughOffsets).map { still.pixel(of: $0)! + $1 }
for _ in 0..<4 {
    withImage(film(moved, still)) { image in
        tracker.follow(image: image, camera: still)
        let surface = tracker.page!.pose
        if let rough = Page(cornerPixels: movedCorners, camera: still, surface: surface) {
            tracker.check(rough, image: image, camera: still)
        }
    }
}
check(millimetres(tracker.page, from: moved) < 1.5, "move: \(millimetres(tracker.page, from: moved)) mm off after a 10 cm move")

// 6. Nothing to see: it must stay where it was.
let before = tracker.page!
let blank = [UInt8](repeating: 120, count: imageWidth * imageHeight)
withImage(blank) { tracker.follow(image: $0, camera: still) }
check(tracker.status == .holding && tracker.page!.largestCornerDistance(to: before) == 0, "covered: the page stays put")

let picture = film(moved, still)
let start = Date()
for _ in 0..<10 { withImage(picture) { tracker.follow(image: $0, camera: still) } }
print("time per look here: \(Int(Date().timeIntervalSince(start) * 100)) ms")

exit(failures == 0 ? 0 : 1)
