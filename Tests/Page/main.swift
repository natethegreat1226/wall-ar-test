// Draws a page in a make-believe room, films it from different places, and
// checks that PageTracker finds it, measures it and follows it.
// Run from the repository folder:
//   swiftc -O App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,PageOutlineShape,Steadier,PageSearch,PageFitter,PageScan,PageTracker}.swift Tests/MakeBelieveRoom.swift Tests/Page/main.swift -o /tmp/page && /tmp/page

import Foundation

var failures = 0

func check(_ passed: Bool, _ name: String) {
    print(passed ? "ok    \(name)" : "FAIL  \(name)")
    if !passed { failures += 1 }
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

/// A clock that goes on by a tenth of a second for every picture.
var clock = 0.0
func follow(_ pixels: [UInt8], _ camera: CameraView) {
    clock += 0.1
    withImage(pixels) { tracker.follow(image: $0, camera: camera, time: clock) }
}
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

// 1b. ARKit's first guess was 10 cm too high, so the page seems smaller. Once the
// table is measured, it's laid there. A page on a pad stays where it is.
func deskPose(_ height: Float) -> PicturePose {
    PicturePose(surfacePoint: Vector(0, height, 0), surfaceNormal: Vector(0, 1, 0),
                cameraPosition: firstCamera.position, cameraUp: -firstCamera.down)
}
var floating = PageTracker()
let roughHigh = Page(cornerPixels: [2, 1, 0, 3].map { roughCorners[$0] }, camera: firstCamera, surface: deskPose(0.1))!
withImage(film(truth, firstCamera)) { image in
    _ = floating.start(with: roughHigh, image: image, camera: firstCamera)
    let before = floating.page?.width ?? 0
    check(!floating.lay(on: deskPose(0.08), image: image, camera: firstCamera, time: 1), "table: a page on a pad isn't moved")
    check(floating.lay(on: deskPose(0), image: image, camera: firstCamera, time: 2), "table: a page 10 cm above the table is laid on it")
    check(millimetres(floating.page, from: truth) < 6, "table: then \(millimetres(floating.page, from: truth)) mm off, width \(before) -> \(floating.page?.width ?? 0)")
}

// 2. Walk around it. The size and the desk's height must come out right.
for angle in stride(from: Float(0), through: 40, by: 4) {
    let view = camera(angleAround: angle, height: 0.45, distance: 0.3)
    follow(film(truth, view), view)
}
check(tracker.isMeasured, "measure: done after \(tracker.scan.viewCount) views")
let sizeError = max(abs(tracker.page!.width - 0.216), abs(tracker.page!.height - 0.263)) * 1000
check(sizeError < 0.5, "measure: size is \(sizeError) mm off")
check(millimetres(tracker.page, from: truth) < 1, "measure: corners are \(millimetres(tracker.page, from: truth)) mm off")

// 3. An arm covers a corner and two sides partly.
let still = camera(angleAround: 20, height: 0.45, distance: 0.3)
var worst: Float = 0
for _ in 0..<8 {
    follow(film(truth, still, handWidth: 0.10), still)
    worst = max(worst, millimetres(tracker.page, from: truth))
}
check(worst < 1.5, "hand: at most \(worst) mm off while covered")

// 4. The paper is pushed 8 mm, which `follow` sees.
let pushed = pageOnDesk(x: 0.006, z: 0.005, turn: 9)
for _ in 0..<12 {
    follow(film(pushed, still), still)
}
check(millimetres(tracker.page, from: pushed) < 1, "push: \(millimetres(tracker.page, from: pushed)) mm off after a small push")

// 5. The paper is moved 10 cm, which needs a fresh search.
let moved = pageOnDesk(x: -0.09, z: 0.04, turn: -12)
/// Follows and searches, as PageWorker does, with corners that are a little off.
func followAndSearch(_ page: Page, times: Int) {
    let corners = Swift.zip(page.corners, roughOffsets).map { still.pixel(of: $0)! + $1 }
    let pixels = film(page, still)
    for _ in 0..<times {
        follow(pixels, still)
        withImage(pixels) { image in
            if let rough = Page(cornerPixels: corners, camera: still, surface: tracker.page!.pose) {
                _ = tracker.check(rough, image: image, camera: still, time: clock)
            }
        }
    }
}
followAndSearch(moved, times: 7)
check(millimetres(tracker.page, from: moved) < 1.5, "move: \(millimetres(tracker.page, from: moved)) mm off after a 10 cm move")

// The same without help from a detector: jumps of 8 cm, one with a turn.
for (name, place) in [
    ("back", pageOnDesk(x: -0.01, z: 0.03, turn: -8)), ("turned", pageOnDesk(x: 0.05, z: -0.02, turn: 35)),
    ("again", moved),
] {
    for _ in 0..<5 { follow(film(place, still), still) }
    check(millimetres(tracker.page, from: place) < 1.5,
          "table search, \(name): \(millimetres(tracker.page, from: place)) mm off after 0.5 s")
}

// Somebody pushes the paper over the table at 10 cm a second, and stops.
var mostBehind: Float = 0
for step in 1...10 {
    let place = pageOnDesk(x: -0.09 + Float(step) * 0.01, z: 0.04, turn: -12 + Float(step) * 2)
    follow(film(place, still), still)
    if step > 3 { mostBehind = max(mostBehind, millimetres(tracker.page, from: place)) }
}
check(mostBehind < 3, "pushing: at most \(mostBehind) mm behind while it moves")
for _ in 0..<5 { follow(film(moved, still), still) }

// The same, faster, and the pushing hand covers the paper's right side.
mostBehind = 0
for step in 1...10 {
    let place = pageOnDesk(x: Float(step) * -0.012, z: 0.04, turn: 8 - Float(step))
    follow(film(place, still, covering: SlidingEdge(from: 0.09)), still)
    if step > 4 { mostBehind = max(mostBehind, millimetres(tracker.page, from: place)) }
}
check(mostBehind < 4, "pushing by hand: at most \(mostBehind) mm behind while it moves")
for _ in 0..<5 { follow(film(moved, still), still) }

// On a pad, the sheet lies 12 mm above the table.
var onPad = moved
onPad.pose.center.y += 0.012
for _ in 0..<15 { follow(film(onPad, still), still) }
check(millimetres(tracker.page, from: onPad) < 2.5, "pad: \(millimetres(tracker.page, from: onPad)) mm off on top of a pad")
for _ in 0..<15 { follow(film(moved, still), still) }
check(millimetres(tracker.page, from: moved) < 2.5, "pad: \(millimetres(tracker.page, from: moved)) mm off after the pad is gone")

// An arm hides most of the page while another sheet lies next to it.
let neighbour = pageOnDesk(x: 0.16, z: 0.04, turn: -12)
let beforeArm = tracker.page!
let armOverPage = film(moved, still, covering: SlidingEdge(from: -0.07))
let otherSheet = film(neighbour, still)
let twoSheets = Swift.zip(armOverPage, otherSheet).map { max($0, $1) }
for _ in 0..<15 { follow(twoSheets, still) }
check(tracker.page!.largestCornerDistance(to: beforeArm) < 0.002,
      "neighbour: moved by \(tracker.page!.largestCornerDistance(to: beforeArm) * 1000) mm to another sheet")

// The paper is turned by 80 degrees, and later lifted by 3 cm.
let turned = pageOnDesk(x: -0.02, z: 0.02, turn: -92)
followAndSearch(turned, times: 7)
check(millimetres(tracker.page, from: turned) < 1.5, "turn: \(millimetres(tracker.page, from: turned)) mm off after a big turn")
var lifted = turned
lifted.pose.center.y = 0.03
followAndSearch(lifted, times: 9)
check(millimetres(tracker.page, from: lifted) < 3, "lift: \(millimetres(tracker.page, from: lifted)) mm off when lifted by 3 cm")
followAndSearch(moved, times: 7)

// A sleeve: a straight edge that slides over the page from the right.
let beforeSleeve = tracker.page!
for step in 0..<30 {
    let sleeve = SlidingEdge(from: 0.12 - Float(step) * 0.004)
    follow(film(moved, still, covering: sleeve), still)
}
check(tracker.page!.largestCornerDistance(to: beforeSleeve) < 0.0015,
      "sleeve: pulled the page by \(tracker.page!.largestCornerDistance(to: beforeSleeve) * 1000) mm")

// 6. Nothing to see: it must stay where it was.
let before = tracker.page!
let blank = [UInt8](repeating: 120, count: imageWidth * imageHeight)
follow(blank, still)
check(tracker.status == .holding && tracker.page!.largestCornerDistance(to: before) == 0, "covered: the page stays put")

let picture = film(moved, still)
let start = Date()
for _ in 0..<10 { follow(picture, still) }
print("time per look here: \(Int(Date().timeIntervalSince(start) * 100)) ms")

// What's printed on the page tells where it is, even without its edges.
var printMemory = PrintMemory()
let learned = pageOnDesk(turn: 5), nudged = pageOnDesk(x: 0.011, z: -0.007, turn: 2)
withImage(film(learned, still, isPrinted: true)) { printMemory.learn(learned, image: $0, camera: still, hand: nil) }
if printMemory.isEmpty {
    print("ok    print memory: too little print on this page to rely on")
} else {
    let shift = withImage(film(nudged, still, isPrinted: true)) { printMemory.find(near: learned, image: $0, camera: still) }
    var placed = learned
    if let shift { placed.pose = shift.applied(to: learned.pose) }
    check(millimetres(placed, from: nudged) < 1.5, "print memory: \(millimetres(placed, from: nudged)) mm off after a nudge")
    let far = pageOnDesk(x: 0.004, z: -0.032, turn: 4)
    placed = learned
    if let shift = withImage(film(far, still, isPrinted: true), { printMemory.find(near: learned, image: $0, camera: still) }) {
        placed.pose = shift.applied(to: learned.pose)
    }
    // The print of this page is mostly a ring, which hardly tells its turn.
    let farOff = length(placed.pose.center - far.pose.center) * 1000
    check(farOff < 1, "print memory: its middle is \(farOff) mm off after a push by 3 cm")
    let elsewhere = withImage(film(pageOnDesk(x: 0.12, turn: 60), still, isPrinted: true)) {
        printMemory.find(near: learned, image: $0, camera: still)
    }
    check(elsewhere == nil, "print memory: doesn't guess when the page is gone")
}

// The scan's four sides.
func zone(_ around: Float, _ down: Float) -> PageScan.Zone? { PageScan.Direction(around: around, down: down).zone }
check(zone(0, 45) == .front && zone(-80, 45) == .left && zone(80, 45) == .right && zone(150, 10) == .above, "scan: knows the four sides")
check(zone(0, 85) == nil && zone(180, 45) == nil, "scan: too low or behind is none of them")

let scanned = pageOnDesk(turn: 0)
check(PageScan.Direction(of: camera(angleAround: 0, height: 0.45, distance: 0.3).position, from: scanned).zone == .front, "scan: the front is at the lower side")
tracker = PageTracker()
let scanStart = camera(angleAround: 0, height: 0.4, distance: 0.35)
_ = withImage(film(scanned, scanStart)) { tracker.start(with: scanned, image: $0, camera: scanStart) }
var sawProgress = false
for angle in [Float(0), 80, -80] {
    let view = camera(angleAround: angle, height: 0.4, distance: 0.35)
    for _ in 0..<13 {
        follow(film(scanned, view), view)
        sawProgress = sawProgress || (tracker.scan.state.progress > 0.2 && tracker.scan.state.progress < 0.9)
    }
}
check(sawProgress, "scan: shows how far a side is")
check(tracker.scan.state.doneZones == [.front, .left, .right], "scan: \(tracker.scan.state.doneZones.map(\.rawValue).sorted()) saved")
check(tracker.scan.state.nextZone == .above && !tracker.scan.state.isComplete, "scan: only above is missing")
let high = camera(angleAround: 0, height: 0.5, distance: 0.1)
for _ in 0..<13 { follow(film(scanned, high), high) }
check(tracker.scan.state.isComplete, "scan: complete after the view from above")
// The paper is pushed. The saved views go along with it.
let pushedScan = pageOnDesk(x: 0.02, z: 0.01, turn: 3)
let viewsBefore = tracker.scan.viewCount
for _ in 0..<12 { follow(film(pushedScan, high), high) }
check(tracker.scan.state.isComplete && tracker.scan.viewCount >= viewsBefore, "scan: a pushed page keeps its views")
check(millimetres(tracker.page, from: pushedScan) < 1.5, "scan: \(millimetres(tracker.page, from: pushedScan)) mm off after the push")

// Squared paper with print. A hand's shadow creeps in at the right side.
let squared = pageOnDesk(turn: 5)
tracker = PageTracker()
_ = withImage(film(squared, scanStart, isPrinted: true)) { tracker.start(with: squared, image: $0, camera: scanStart) }
for angle in stride(from: Float(-20), through: 20, by: 5) {
    let view = camera(angleAround: angle, height: 0.4, distance: 0.35)
    for _ in 0..<2 { follow(film(squared, view, isPrinted: true), view) }
}
for _ in 0..<25 { follow(film(squared, still, isPrinted: true), still) }
check(tracker.isMeasured, "print: the page is measured")
let settled = tracker.page!
worst = 0
for step in 0..<30 {
    let shadow = SlidingEdge(from: squared.width / 2 - Float(min(step, 20)) * 0.0004)
    let picture = film(squared, still, covering: shadow, isPrinted: true)
    clock += 0.1
    withImage(picture) { tracker.follow(image: $0, camera: still, time: clock, isTouched: true) }
    worst = max(worst, millimetres(tracker.page, from: settled))
}
check(worst < 0.4, "print: a shadow at the edge pulls the page by \(worst) mm")
// It's pushed one square on, which looks nearly the same, and then further.
for (name, place) in [
    ("one square", pageOnDesk(x: 0.005, turn: 5)), ("three squares", pageOnDesk(x: 0.005, z: 0.015, turn: 5)),
    ("far", pageOnDesk(x: -0.05, z: 0.03, turn: -9)),
] {
    for _ in 0..<12 { follow(film(place, still, isPrinted: true), still) }
    check(millimetres(tracker.page, from: place) < 1, "print: \(millimetres(tracker.page, from: place)) mm off after a push, \(name)")
}
// After a push of three squares, the lines can look like all four edges. That
// depends on the camera noise, so it's tried a few times.
let measured = tracker
worst = 0
for _ in 0..<6 {
    tracker = measured
    for place in [pageOnDesk(x: 0.005, turn: 5), pageOnDesk(x: 0.005, z: 0.015, turn: 5)] {
        for _ in 0..<12 { follow(film(place, still, isPrinted: true), still) }
        worst = max(worst, millimetres(tracker.page, from: place))
    }
}
check(worst < 1, "print: at most \(worst) mm off after six more pushes")

exit(failures == 0 ? 0 : 1)
