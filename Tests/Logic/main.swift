// Checks the parts that don't need an iPhone: the placing maths and the report.
// Run from the repository folder:
//   swiftc App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,PageOutlineShape,PageTracker,HandMask,PictureLayout,TestReport}.swift Tests/Logic/main.swift -o /tmp/logic && /tmp/logic

import Foundation

var failures = 0

func check(_ passed: Bool, _ name: String) {
    print(passed ? "ok    \(name)" : "FAIL  \(name)")
    if !passed { failures += 1 }
}

func isClose(_ a: Vector, _ b: Vector) -> Bool {
    length(a - b) < 0.0001
}

// A wall 2 m in front of a viewer who holds the phone tilted.
let viewer = Vector(0, 1.5, 0)
let tiltedUp = normalized(Vector(0.4, 0.9, 0.1))
let wall = PicturePose(
    surfacePoint: Vector(0, 1.5, -2),
    surfaceNormal: Vector(0, 0, -1), // Pointing into the wall on purpose.
    cameraPosition: viewer,
    cameraUp: tiltedUp
)
check(isClose(wall.normal, Vector(0, 0, 1)), "wall: the picture faces the viewer")
check(isClose(wall.up, Vector(0, 1, 0)), "wall: the picture is upright when the phone is tilted")
check(isClose(wall.right, Vector(1, 0, 0)), "wall: the picture is not mirrored")
check(wall.viewingAngle(from: viewer) < 0.1, "wall: straight in front is 0 degrees")
check(abs(wall.viewingAngle(from: Vector(2, 1.5, 0)) - 45) < 0.1, "wall: 2 m to the side is 45 degrees")

let aimedAt = normalized(Vector(0.3, 1.6, -2) - viewer)
let spot = wall.spot(alongRayFrom: viewer, direction: aimedAt)
check(spot.map { abs($0.right - 0.3) < 0.001 && abs($0.up - 0.1) < 0.001 } ?? false,
      "wall: aiming finds the right spot")
check(wall.spot(alongRayFrom: viewer, direction: Vector(0, 0, 1)) == nil, "wall: aiming behind you finds nothing")
check(wall.spot(alongRayFrom: viewer, direction: Vector(1, 0, 0)) == nil, "wall: aiming along the wall finds nothing")

// The same detail seen from another place must give no drift.
let fromTheSide = Vector(1.5, 1.2, -0.5)
let again = wall.spot(alongRayFrom: fromTheSide, direction: normalized(Vector(0.3, 1.6, -2) - fromTheSide))
check(driftBetween(spot, again) < 0.001, "drift: no drift when nothing moved")

func driftBetween(_ a: PicturePose.Spot?, _ b: PicturePose.Spot?) -> Float {
    guard let a, let b else { return .infinity }
    return a.distance(to: b)
}

let table = PicturePose(
    surfacePoint: Vector(0, 0.7, -0.5),
    surfaceNormal: Vector(0, 1, 0),
    cameraPosition: viewer,
    cameraUp: normalized(Vector(0, 0.5, -0.8))
)
check(isClose(table.up, Vector(0, 0, -1)), "table: the picture's top points away from the viewer")

var report = TestReport()
check(report.text(device: "d", picture: "p").contains("no data"), "report: works when empty")
for second in 0..<200 {
    report.add(.init(time: Double(second), tracking: second < 50 ? "Starting" : "Good", surface: "measured",
                     featurePoints: 120, distance: 1.25, angle: 30, correction: 0.004))
}
report.addDriftCheck(0.012, at: 120)
report.addDriftCheck(0.034, at: 150)
let text = report.text(device: "iPhone17,3", picture: "test grid")
check(text.contains("Good 75%, Starting 25%"), "report: tracking summary")
check(text.contains("worst 3.4 cm"), "report: worst drift")
check(text.contains("199, Good, measured, 120, 125, 30, 0.4"), "report: timeline line")
check(!text.contains("\n100, Good"), "report: old seconds are left out")

report.add(.init(time: 200, tracking: "Good", surface: "measured", featurePoints: 90, distance: 0.4, angle: 45, correction: 0.001,
                 page: .init(status: "holding", edgesVisible: 0.4, shift: 0.0012, mismatch: 0.8, milliseconds: 12)))
let pageText = report.text(device: "d", picture: "p")
check(pageText.contains("| holding, 40%, 1.2, 0.8, 12"), "report: page numbers in the timeline")
check(pageText.contains("covered 100% of the time"), "report: page summary")
check(abs(report.recentMovement(seconds: 30).last! - 1.2) < 0.01, "report: graph uses the page")
check(report.data(device: "d", picture: "p", roomPoints: [viewer], phonePath: [viewer]) != nil, "report: data file")

// The picture's place on the page, and the hand mask carried over to it.
let letter = Page(pose: wall, width: 0.216, height: 0.279)
var layout = PictureLayout()
check(abs(layout.size(shape: 2, page: letter).height - 0.279) < 0.001, "layout: a tall picture fits the page's height")
layout.quarterTurn()
check(abs(layout.size(shape: 2, page: letter).height - 0.216) < 0.001, "layout: a turned picture fits the page's width")
for _ in 0..<3 { layout.quarterTurn() }
check(abs(layout.rotation) < 0.001, "layout: four quarter turns end where they began")

// Cover the page's right quarter.
let rightQuarter = (0..<HandMask.rows * HandMask.columns).map { $0 % HandMask.columns >= HandMask.columns * 3 / 4 }
func maskValue(_ layout: PictureLayout, x: Float, y: Float) -> UInt8 {
    let mask = MaskPicture(isCovered: rightQuarter, pageWidth: 0.2, pageHeight: 0.2, layout: layout, pictureSize: (0.2, 0.2))
    return mask.pixels[Int(y * Float(mask.height - 1)) * mask.width + Int(x * Float(mask.width - 1))]
}
check(maskValue(PictureLayout(), x: 0.9, y: 0.5) == 0, "mask: hides the picture under the hand")
check(maskValue(PictureLayout(), x: 0.5, y: 0.5) == 255, "mask: shows the rest")
check(maskValue(PictureLayout(right: 0.05), x: 0.7, y: 0.5) == 0, "mask: follows a moved picture")
// Turned counter-clockwise, the picture's lower edge lies on the page's right side.
check(maskValue(PictureLayout(rotation: .pi / 2), x: 0.5, y: 0.95) == 0, "mask: follows a turned picture")
check(maskValue(PictureLayout(rotation: .pi / 2), x: 0.95, y: 0.5) == 255, "mask: a turned picture shows elsewhere")

// The coach.
var coach = Coach()
coach.update(.init(isOnPaper: true, light: 60, angle: 30, distance: 0.4))
check(coach.tip == nil, "coach: waits before it speaks")
coach.update(.init(isOnPaper: true, light: 60, angle: 30, distance: 0.4))
check(coach.tip?.contains("dark") == true, "coach: says that it's dark")
check(Coach.tip(for: .init(isOnPaper: true, light: 900, angle: 35, distance: 0.4)) == nil, "coach: silent when all is well")
check(Coach.tip(for: .init(isOnPaper: true, light: nil, angle: 75, distance: 0.4)) != nil, "coach: sees a flat view")
check(Coach.tip(for: .init(isOnPaper: false, light: 900, angle: 20, distance: 3)) == nil, "coach: a far wall is fine")

// A room that ARKit doesn't recognize again.
var lostRoom = LostRoom()
check(lostRoom.update(isLost: true, work: .nothing, time: 1) == .startFresh, "lost room: nothing to lose, so it starts fresh")
lostRoom = LostRoom()
check(lostRoom.update(isLost: true, work: .page, time: 1) == .wait, "lost room: a page gets a few seconds")
check(lostRoom.update(isLost: true, work: .page, time: 4) == .wait, "lost room: still waiting")
check(lostRoom.update(isLost: true, work: .page, time: 7) == .startFresh, "lost room: then the page is looked for again")
check(lostRoom.update(isLost: false, work: .wall, time: 8) == .wait, "lost room: found again")
check(lostRoom.update(isLost: true, work: .wall, time: 9) == .wait, "lost room: the time starts again")
check(lostRoom.update(isLost: true, work: .wall, time: 20) == .ask, "lost room: a picture on a wall isn't given up")

// A table that ARKit doesn't know yet, worked out from the paper's corners.
var guessSeed: UInt64 = 5
func roughly(_ page: Page, _ camera: CameraView) -> [Pixel] {
    page.corners.compactMap { camera.pixel(of: $0) }.map { pixel in
        func error() -> Float {
            guessSeed = guessSeed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(guessSeed >> 40) / Float(1 << 24) * 8 - 4 // Vision is about 4 pixels off.
        }
        return pixel + Pixel(error(), error())
    }
}
func phone(_ x: Float, _ y: Float, _ z: Float) -> CameraView {
    let forward = normalized(-Vector(x, y, z))
    let right = normalized(cross(forward, Vector(0, 1, 0)))
    return CameraView(
        position: Vector(x, y, z), right: right, down: cross(forward, right), forward: forward,
        focalLength: Pixel(1450, 1450), opticalCenter: Pixel(960, 720)
    )
}
for (name, width, height, isStandard) in [
    ("Letter", 0.2159, 0.2794, true), ("A4", 0.21, 0.297, true), ("A5", 0.148, 0.21, true), ("notebook", 0.17, 0.235, false),
] as [(String, Float, Float, Bool)] {
    let sheet = Page(
        pose: PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 0, -1), normal: Vector(0, 1, 0)),
        width: width, height: height
    )
    var worst: Float = 0
    var firstAnswer = 0
    for start in 0..<20 {
        var guess = TableGuess()
        for i in 0..<30 {
            let camera = phone(0.05 + 0.01 * Float(i), 0.4 + 0.01 * Float(start), 0.2)
            if let table = guess.table(under: [roughly(sheet, camera)], camera: camera, time: Double(i) * 0.1) {
                worst = max(worst, abs(table.center.y))
                firstAnswer = max(firstAnswer, i)
                break
            }
        }
    }
    print("  table guess, \(name): at most \(worst * 1000) mm off, after \(firstAnswer) cm")
    check(worst < (isStandard ? 0.02 : 0.05) && firstAnswer > 0, "table guess: a phone that moves, \(name)")
}
let sheetOnTable = Page(
    pose: PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 0, -1), normal: Vector(0, 1, 0)),
    width: 0.21, height: 0.297
)
let standing = phone(0, 0.4, 0.25)
var standGuess = TableGuess()
check(standGuess.table(under: [roughly(sheetOnTable, standing)], camera: standing, time: 0) == nil, "table guess: one look isn't enough")
check(abs(standGuess.table(under: [roughly(sheetOnTable, standing)], camera: standing, time: 2)?.center.y ?? 1) < 0.02, "table guess: a phone on a stand sees A4")

// Moving a page many times must not stretch it. It once did, on a real phone.
var movedPose = wall
var mark = wall
var movedCamera = CameraView(
    position: Vector(0, 0, 1), right: Vector(1, 0, 0), down: Vector(0, -1, 0), forward: Vector(0, 0, -1),
    focalLength: Pixel(1000, 1000), opticalCenter: Pixel(960, 720)
)
for i in 0..<3000 {
    let step = Shift(right: 0.003 * Float(sin(Double(i))), up: 0.002, turn: 0.01 * Float(cos(Double(i) * 1.7)))
    let moved = step.applied(to: movedPose)
    mark = mark.carried(from: movedPose, to: moved)
    movedCamera = movedCamera.carried(from: movedPose, to: moved)
    movedPose = moved
    // The marks move it as well, the other way round.
    let markMoved = step.applied(to: mark)
    movedPose = movedPose.carried(from: mark, to: markMoved)
    mark = markMoved
}
let lengths = [
    movedPose.right, movedPose.up, movedPose.normal, mark.right, mark.normal,
    movedCamera.right, movedCamera.down, movedCamera.forward,
].map { abs(length($0) - 1) }
check(lengths.allSatisfy { $0 < 0.00001 }, "moving: after 6000 moves nothing is stretched")
check(abs(dot(movedPose.right, movedPose.up)) < 0.00001, "moving: the corners are still square")

// The data next to a test clip.
let clip = TestClip(device: "d", picture: "p", startInReport: 3, pictures: [
    .init(time: 0, tracking: "Good", camera: [1], lens: [1, 1, 0, 0], handShare: 0, pictureState: "shows"),
])
let clipFile = FileManager.default.temporaryDirectory.appendingPathComponent("clip.mp4")
try Data([0, 0, 0, 8] + "free".utf8).write(to: clipFile)
try clip.save(into: clipFile)
let clipBytes = try Data(contentsOf: clipFile)
check(clipBytes.count == 8 + Int(clipBytes[10]) * 256 + Int(clipBytes[11]), "clip: the data's length is right")
check(clipBytes[12..<32] == Data(("uuid" + TestClip.marker).utf8), "clip: the data can be found")

// The red mask's place on the screen.
let screenCorners = [Pixel(100, 50), Pixel(300, 80), Pixel(340, 400), Pixel(60, 380)]
let map = FlatMap(width: 108, height: 144, corners: screenCorners)!
let mapped = [map.place(x: 0, y: 0), map.place(x: 108, y: 0), map.place(x: 108, y: 144), map.place(x: 0, y: 144)]
let mapError = zip(mapped, screenCorners).map { abs($0.x - $1.x) + abs($0.y - $1.y) }.max()!
check(mapError < 0.01, "red mask: its corners are \(mapError) points off")

// A mask's edge must be soft, not a stair.
let softMask = MaskPicture(isCovered: rightQuarter, pageWidth: 0.2, pageHeight: 0.2, layout: PictureLayout(), pictureSize: (0.2, 0.2))
let softRow = softMask.pixels[(softMask.height / 2 * softMask.width)..<((softMask.height / 2 + 1) * softMask.width)]
check(softRow.filter { $0 > 5 && $0 < 250 }.count >= 3, "mask: the edge fades")

// The pen in a hand. Seen straight from above, 0.5 mm in every pixel.
struct Paint { var y: UInt8; var blue: UInt8; var red: UInt8 }
let bare = Paint(y: 180, blue: 120, red: 134)
let skin = Paint(y: 120, blue: 108, red: 156)
let shade = Paint(y: 95, blue: 122, red: 133)
let penBlue = Paint(y: 50, blue: 150, red: 118)
/// Paints a page of 21.6 x 28.8 cm. The place is given in centimetres from its top left corner.
func handLook(_ finder: inout PenFinder, time: Double, people: (Float, Float) -> Bool, paint: (Float, Float) -> Paint) {
    let squares = (0..<HandMask.rows * HandMask.columns).map {
        people((Float($0 % HandMask.columns) + 0.5) / 5, (Float($0 / HandMask.columns) + 0.5) / 5)
    }
    look(time: time, paint: paint) { page, image, camera in
        finder.update(page: page, image: image, camera: camera, people: squares, time: time)
    }
}
func look(time: Double, paint: (Float, Float) -> Paint, action: (Page, ColorImage, CameraView) -> Void) {
    let (width, height) = (432, 576)
    var gray = [UInt8](repeating: 0, count: width * height)
    var colors = [UInt8](repeating: 128, count: width * height / 2)
    for y in 0..<height {
        for x in 0..<width {
            let color = paint(Float(x) / 20, Float(y) / 20)
            gray[y * width + x] = color.y
            if y % 2 == 0, x % 2 == 0 {
                colors[y / 2 * width + x] = color.blue
                colors[y / 2 * width + x + 1] = color.red
            }
        }
    }
    let page = Page(pose: PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1)),
                    width: 0.216, height: 0.288)
    let camera = CameraView(position: Vector(0, 0, 0.5), right: Vector(1, 0, 0), down: Vector(0, -1, 0), forward: Vector(0, 0, -1),
                            focalLength: Pixel(1000, 1000), opticalCenter: Pixel(216, 288))
    gray.withUnsafeBufferPointer { grayBytes in
        colors.withUnsafeBufferPointer { colorBytes in
            let image = ColorImage(gray: GrayImage(pixels: grayBytes.baseAddress!, width: width, height: height, bytesPerRow: width),
                                   colors: colorBytes.baseAddress!, colorBytesPerRow: width)
            action(page, image, camera)
        }
    }
}
func isHand(_ x: Float, _ y: Float) -> Bool { x > 12 && y > 12 && y < 20 }
let inkRed = Paint(y: 90, blue: 95, red: 215)
/// A slanted pen that sticks out of the hand and is seen between the fingers.
func isPen(_ x: Float, _ y: Float, shift: Float = 0) -> Bool {
    let along = (x - 9 - shift) * 0.906 - (y - 18) * 0.423
    let across = (x - 9 - shift) * 0.423 + (y - 18) * 0.906
    return along > 0 && along < 12 && abs(across) < 0.4
}
func isFinger(_ x: Float, _ y: Float) -> Bool { x > 12 && x < 14.5 }
/// The hand with its shadow, a drawn line, and a ruler that lies elsewhere.
func scene(_ x: Float, _ y: Float, pen: Paint?, shift: Float = 0) -> Paint {
    if let pen, isPen(x, y, shift: shift), !isFinger(x, y) { return pen }
    if isHand(x, y) { return skin }
    if x > 11, y > 11, y < 21 { return shade }
    if x < 11, abs(y - 18) < 0.04 { return penBlue }
    if x < 3, y < 6 { return penBlue }
    return bare
}
func isSeen(_ x: Float, _ y: Float) -> Bool { isHand(x, y) && (!isPen(x, y) || isFinger(x, y)) }
func learned() -> PenFinder {
    var finder = PenFinder()
    for i in 0..<20 { handLook(&finder, time: Double(i) / 30, people: { _, _ in false }, paint: { _, _ in bare }) }
    return finder
}
func far(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { ((a - b) * (a - b)).sum().squareRoot() }

for (name, ink) in [("blue", penBlue), ("red", inkRed)] {
    var finder = learned()
    handLook(&finder, time: 0.7, people: { _, _ in false }) { x, y in scene(x, y, pen: ink) }
    check(finder.pen == nil, "pen: nothing is hidden while Apple sees no hand")
    for i in 0..<5 { handLook(&finder, time: 0.73 + Double(i) / 30, people: isSeen) { x, y in scene(x, y, pen: ink) } }
    // From the page's middle, which is at 10.8 and 14.4 cm. The other end lies
    // on the hand, where it doesn't matter how far the bar goes.
    let tip = SIMD2<Float>(-0.018, -0.036), tail = SIMD2<Float>(0.0907, 0.0147)
    let tipError = finder.pen.map { far($0.tip, tip) } ?? 9
    let tailError = finder.pen.map { $0.distance(to: tail) } ?? 9
    check(tipError < 0.006 && tailError < 0.002, "pen: the \(name) one's tip is \(tipError * 1000) mm off, its other end \(tailError * 1000) mm")
    check(abs((finder.pen?.halfWidth ?? 0) - 0.004) < 0.0012, "pen: it's \((finder.pen?.halfWidth ?? 0) * 2000) mm wide instead of 8")
    handLook(&finder, time: 0.95, people: { _, _ in false }) { x, y in scene(x, y, pen: ink) }
    check(finder.pen != nil, "pen: it stays when Apple misses the hand once")
    for i in 0..<12 { handLook(&finder, time: 1 + Double(i) / 30, people: { _, _ in false }) { x, y in scene(x, y, pen: ink) } }
    check(finder.pen == nil, "pen: it's gone soon after the hand")
    handLook(&finder, time: 1.45, people: isSeen) { x, y in scene(x, y, pen: ink) }
    check(finder.pen != nil, "pen: it isn't learned in a moment without a hand")
}
// Apple's detection often takes the pen between the fingers for the hand.
var swallowed = learned()
for i in 0..<5 { handLook(&swallowed, time: 0.7 + Double(i) / 30, people: isHand) { x, y in scene(x, y, pen: penBlue) } }
let swallowedError = swallowed.pen.map { far($0.tip, SIMD2(-0.018, -0.036)) } ?? 9
check(swallowedError < 0.004, "pen: the tip is \(swallowedError * 1000) mm off when the rest counts as the hand")
var emptyHand = learned()
for i in 0..<10 { handLook(&emptyHand, time: 0.7 + Double(i) / 30, people: isHand) { x, y in scene(x, y, pen: nil) } }
check(emptyHand.pen == nil, "pen: a hand without one has none, also with a shadow, a line and a ruler")
// 20 cm a second to the right.
var quickHand = learned()
for i in 0..<10 {
    let shift = Float(i) * 20 / 30 - 6
    handLook(&quickHand, time: 0.7 + Double(i) / 30, people: { x, y in isHand(x - shift, y) && !(isPen(x, y, shift: shift) && !isFinger(x - shift, y)) }) { x, y in
        isPen(x, y, shift: shift) && !isFinger(x - shift, y) ? penBlue : isHand(x - shift, y) ? skin : bare
    }
}
if let now = quickHand.pen, let later = quickHand.pen(after: 0.035) {
    let ahead = later.tip.x - now.tip.x
    check(ahead > 0.003 && ahead < 0.009, "pen: \(ahead * 1000) mm ahead of a hand that moves 7 mm")
} else {
    check(false, "pen: found in a quick hand")
}

// The pen's hole in the picture.
let bar = PenBar(tip: SIMD2(-0.05, 0), end: SIMD2(0.05, 0), halfWidth: 0.005)
let barCover: [Float] = (0..<HandMask.rows * HandMask.columns).map { square in
    bar.distance(to: SIMD2(
        ((Float(square % HandMask.columns) + 0.5) / Float(HandMask.columns) - 0.5) * 0.216,
        (0.5 - (Float(square / HandMask.columns) + 0.5) / Float(HandMask.rows)) * 0.288
    )) < 0 ? 1 : 0
}
func penHole(_ layout: PictureLayout, x: Float, y: Float, shift: SIMD2<Float> = .zero) -> UInt8 {
    let mask = MaskPicture(cover: barCover, shift: shift, pageWidth: 0.216, pageHeight: 0.288, layout: layout, pictureSize: (0.2, 0.2))
    return mask.pixels[Int(y * Float(mask.height - 1)) * mask.width + Int(x * Float(mask.width - 1))]
}
check(penHole(PictureLayout(), x: 0.3, y: 0.5) == 0 && penHole(PictureLayout(), x: 0.7, y: 0.51) == 0, "pen: the picture is hidden on it")
check(penHole(PictureLayout(), x: 0.5, y: 0.44) == 255 && penHole(PictureLayout(), x: 0.2, y: 0.5) == 255, "pen: and shows beside it")
check(penHole(PictureLayout(rotation: .pi / 2), x: 0.5, y: 0.3) == 0 && penHole(PictureLayout(rotation: .pi / 2), x: 0.3, y: 0.5) == 255, "pen: also in a turned picture")
check(penHole(PictureLayout(up: 0.05), x: 0.5, y: 0.75) == 0 && penHole(PictureLayout(up: 0.05), x: 0.5, y: 0.5) == 255, "pen: also in a moved picture")

check(penHole(PictureLayout(), x: 0.5, y: 0.4, shift: SIMD2(0, 0.02)) == 0 && penHole(PictureLayout(), x: 0.5, y: 0.5, shift: SIMD2(0, 0.02)) == 255, "pen: ahead of a pen that moves up")

// What's hidden is what the camera sees, not the straight bar.
var drawing = learned()
for i in 0..<5 {
    handLook(&drawing, time: 0.7 + Double(i) / 30, people: isHand) { x, y in
        // A line was just drawn, up to the pen's tip.
        x > 5 && x < 9.2 && abs(y - 18) < 0.05 ? penBlue : scene(x, y, pen: penBlue)
    }
}
func isPenHidden(_ x: Float, _ y: Float) -> Bool { drawing.cover[Int(y * 5) * HandMask.columns + Int(x * 5)] > 0.4 }
check(isPenHidden(10.5, 17.3) && isPenHidden(11.5, 16.8), "pen: it's hidden between its tip and the hand")
check(!isPenHidden(6, 18) && !isPenHidden(8, 18), "pen: a line that was just drawn isn't hidden")
check(!isPenHidden(11.5, 14), "pen: a shadow isn't hidden")
check(emptyHand.cover.filter { $0 > 0.4 }.count < 30, "pen: next to nothing is hidden beside a hand without one, \(emptyHand.cover.filter { $0 > 0.4 }.count) squares")

// A black pen with a tip of grey metal. Neither has a colour of its own.
let black = Paint(y: 20, blue: 128, red: 128)
let metal = Paint(y: 120, blue: 128, red: 128)
// In bright light, black plastic is dark grey.
let darkGrey = Paint(y: 62, blue: 128, red: 128)
for (kind, black) in [("black", black), ("black, brightly lit", darkGrey)] {
    for (name, people) in [("around it", isSeen), ("and on it", isHand)] {
        var finder = learned()
        for i in 0..<5 {
            handLook(&finder, time: 0.7 + Double(i) / 30, people: people) { x, y in scene(x, y, pen: x < 12 ? metal : black) }
        }
        func isHidden(_ x: Float, _ y: Float) -> Bool { finder.cover[Int(y * 5) * HandMask.columns + Int(x * 5)] > 0.4 }
        check(isHidden(10, 17.6) && isHidden(11.5, 16.8), "pen: a grey tip is hidden, with Apple's hand \(name), \(kind)")
        check(isHidden(17, 14.3), "pen: a black barrel is hidden, with Apple's hand \(name), \(kind)")
        check(!isHidden(8, 18.3) && !isHidden(11.5, 14), "pen: paper and shadow beside a black pen aren't, with Apple's hand \(name), \(kind)")
    }
}
// Apple's detection leaves out the fingers that hold the pen.
var missedFinger = learned()
for i in 0..<5 {
    handLook(&missedFinger, time: 0.7 + Double(i) / 30, people: { x, y in isSeen(x, y) && x > 14 }) { x, y in scene(x, y, pen: penBlue) }
}
check([(13, 14), (13, 19), (10.5, 17.3)].allSatisfy { missedFinger.cover[Int($0.1 * 5) * HandMask.columns + Int($0.0 * 5)] > 0.4 },
      "pen: fingers that Apple leaves out are hidden, and the tip beyond them")
check(missedFinger.cover[70 * HandMask.columns + 57] < 0.4, "pen: their shadow isn't")

// Apple's detection takes the whole sheet for a person.
var wholeSheet = learned()
for i in 0..<5 { handLook(&wholeSheet, time: 0.7 + Double(i) / 30, people: isSeen) { x, y in scene(x, y, pen: penBlue) } }
check(wholeSheet.correctedHand == nil, "pen: Apple's hand is trusted when it's right")
for i in 0..<5 { handLook(&wholeSheet, time: 0.9 + Double(i) / 30, people: { _, _ in true }) { x, y in scene(x, y, pen: penBlue) } }
if let corrected = wholeSheet.correctedHand {
    func isCovered(_ x: Float, _ y: Float) -> Bool { corrected[Int(y * 5) * HandMask.columns + Int(x * 5)] }
    check(isCovered(18, 18.8) && !isCovered(6, 8) && !isCovered(6, 25), "pen: only the hand is hidden when Apple takes the sheet for a person")
    check(wholeSheet.pen != nil, "pen: found then too")
} else {
    check(false, "pen: it notices when Apple takes the sheet for a person")
}

// Our own mask for the whole hand, without Apple's detection.
var colorMask = ColorMask()
func colorLook(_ time: Double, paint: (Float, Float) -> Paint) {
    look(time: time, paint: paint) { page, image, camera in colorMask.update(page: page, image: image, camera: camera, time: time) }
}
func isMasked(_ x: Float, _ y: Float) -> Bool { colorMask.cover[Int(y * 5) * HandMask.columns + Int(x * 5)] > 0.4 }
for i in 0..<20 { colorLook(Double(i) / 30) { _, _ in bare } }
check(!colorMask.cover.contains { $0 > 0 }, "whole hand: nothing is hidden on a bare page")
for i in 0..<5 { colorLook(0.7 + Double(i) / 30) { x, y in scene(x, y, pen: penBlue) } }
check(isMasked(18, 18.8) && isMasked(13, 14), "whole hand: the hand is hidden")
check(isMasked(10.5, 17.3) && isMasked(17, 14.3), "whole hand: the pen too")
check(!isMasked(6, 18) && !isMasked(6, 8), "whole hand: a line and bare paper aren't")
// Two hands close to the paper keep nearly all light away from the space between them.
for i in 0..<5 { colorLook(0.85 + Double(i) / 30) { x, y in y > 24 && x < 9 ? Paint(y: 80, blue: 124, red: 131) : scene(x, y, pen: penBlue) } }
check(!isMasked(4, 26), "whole hand: a dark shadow isn't a hand")
check(isMasked(18, 18.8), "whole hand: the hand beside it is")
// The hand rests on the page for a minute.
for i in 0..<120 { colorLook(1 + Double(i) / 2) { x, y in scene(x, y, pen: nil) } }
check(isMasked(18, 18.8) && isMasked(13, 14), "whole hand: a hand that rests for a minute stays hidden")
for i in 0..<5 { colorLook(62 + Double(i) / 30) { _, _ in bare } }
check(!isMasked(18, 18.8) && !isMasked(13, 14), "whole hand: the picture is back when the hand is gone")

// A wide shadow lies where the pen points to.
var shadowFinder = PenFinder()
for i in 0..<20 { handLook(&shadowFinder, time: Double(i) / 30, people: { _, _ in false }) { _, _ in bare } }
for i in 0..<5 {
    handLook(&shadowFinder, time: 0.7 + Double(i) / 30, people: isHand) { x, y in
        let color = scene(x, y, pen: penBlue)
        return x < 12 && y > 15 && y < 25 && !isPen(x, y) ? shade : color
    }
}
func isInCover(_ x: Float, _ y: Float) -> Bool { shadowFinder.cover[Int(y * 5) * HandMask.columns + Int(x * 5)] > 0.4 }
check(isInCover(9.6, 17.7), "pen in a shadow: it's hidden up to its tip")
check(!isInCover(6.3, 19.3) && !isInCover(5.4, 19.7), "pen in a shadow: the shadow past the tip isn't")

// The enlarged view.
var viewZoom = ViewZoom()
let screenSize = CGSize(width: 400, height: 800)
viewZoom.show(CGPoint(x: 50, y: -100), scale: 3, screen: screenSize)
check(viewZoom.offset == CGPoint(x: -150, y: 300), "zoom: the chosen place comes to the middle")
viewZoom.enlarge(by: 1.5, around: CGPoint(x: 30, y: 40), screen: screenSize)
// The place under the finger was (30 + 150) / 3 and (40 - 300) / 3.
check(abs(60 * viewZoom.scale + viewZoom.offset.x - 30) < 0.01 && abs(-260 / 3 * viewZoom.scale + viewZoom.offset.y - 40) < 0.01, "zoom: the place between the fingers stays")
viewZoom.move(by: CGPoint(x: 9999, y: -9999), screen: screenSize)
check(viewZoom.offset == CGPoint(x: 3.5 * 200, y: -3.5 * 400), "zoom: no empty rim")
viewZoom.enlarge(by: 0.01, around: .zero, screen: screenSize)
check(viewZoom == ViewZoom(), "zoom: back to normal")

// Apple's hand in a test clip.
let someSquares = (0..<HandMask.rows * HandMask.columns).map { $0 % 7 == 0 || $0 % 11 == 3 }
check(TestClip.unpacked(TestClip.packed(someSquares), count: someSquares.count) == someSquares, "clip: the hand comes out as it went in")

// The picture glides to the page's place: gently when it's near, at once when it's far.
let flatPose = PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1))
func glided(from distance: Float, frames: Int) -> [Float] {
    var glide = Glide()
    _ = glide.next(towards: flatPose, reach: 0.18, time: 0)
    var target = flatPose
    target.center.x = distance
    return (1...frames).map { glide.next(towards: target, reach: 0.18, time: Double($0) / 30).center.x / distance }
}
check(glided(from: 0.001, frames: 1)[0] < 0.25, "glide: a tiny correction starts gently")
check(glided(from: 0.001, frames: 30)[29] > 0.98, "glide: and arrives")
check(glided(from: 0.02, frames: 1)[0] > 0.95, "glide: a pushed page is followed at once")
check(zip(glided(from: 0.006, frames: 20), glided(from: 0.006, frames: 20).dropFirst()).allSatisfy { $0 <= $1 && $1 <= 1.0001 }, "glide: never too far and never back")
let shares = stride(from: Float(0.0005), to: 0.012, by: 0.0005).map { glided(from: $0, frames: 1)[0] }
check(zip(shares, shares.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.1 }, "glide: no hard limit between slow and fast")

// Somebody pushes the page to and fro. It's seen 30 times a second, each time 0.05 s
// late and 0.3 mm off. Returns how far off the picture is typically and at most.
func lag(amplitude: Float, turnsPerSecond: Double, knowsSpeed: Bool, stopsAt end: Double = .infinity) -> (typical: Float, most: Float, after: Float) {
    var glide = Glide()
    func place(_ time: Double) -> Float { amplitude * Float(sin(min(time, end) * turnsPerSecond * 2 * .pi)) }
    var wrong: [Float] = [], after: [Float] = []
    for frame in 0..<240 {
        let time = Double(frame) / 60
        let look = ((time - 0.05) * 30).rounded(.down)
        let noise: Float = Int(look) % 2 == 0 ? 0.0003 : -0.0003
        let seen = look / 30
        var page = flatPose
        page.center.x = place(seen) + noise
        let speed = Shift(right: (place(seen) + 2 * noise - place(seen - 1 / 30)) * 30)
        let shown = glide.next(
            towards: page, reach: 0.18, time: time, speed: knowsSpeed ? speed : Shift(), seen: seen
        )
        let off = abs(shown.center.x - place(time))
        if time > 0.2 { wrong.append(off) }
        if time > end + 0.2 { after.append(off) }
    }
    return (wrong.sorted()[wrong.count / 2], wrong.max()!, after.max() ?? 0)
}
for (amplitude, turns) in [(Float(0.03), 1.2), (0.05, 0.7), (0.015, 2)] {
    let old = lag(amplitude: amplitude, turnsPerSecond: turns, knowsSpeed: false)
    let new = lag(amplitude: amplitude, turnsPerSecond: turns, knowsSpeed: true)
    print("  pushed \(amplitude * 100) cm to and fro: typical \(old.typical * 1000) -> \(new.typical * 1000) mm, at most \(old.most * 1000) -> \(new.most * 1000) mm")
    check(new.typical < old.typical * 0.5 && new.most < old.most * 0.8, "glide: the speed takes most of the lag away")
}
let stopped = lag(amplitude: 0.03, turnsPerSecond: 1.2, knowsSpeed: true, stopsAt: 1.6)
check(stopped.after < 0.001, "glide: the picture is at rest soon after the page")
let resting = lag(amplitude: 0, turnsPerSecond: 1, knowsSpeed: true)
check(resting.most < 0.0004, "glide: a page at rest isn't moved by small errors")

// On paper, the page's edges cut the picture. The page is 0.2 x 0.3, the picture fits it.
func shapeArea(_ shape: [SIMD2<Float>]) -> Float {
    shape.indices.reduce(0) { sum, i in
        let (a, b) = (shape[i], shape[(i + 1) % shape.count])
        return sum + (a.x * b.y - a.y * b.x) / 2
    }
}
func cut(_ layout: PictureLayout, size: (width: Float, height: Float) = (0.2, 0.3)) -> [SIMD2<Float>] {
    layout.partOnPage(width: 0.2, height: 0.3, pictureSize: size)
}
check(abs(shapeArea(cut(PictureLayout())) - 0.06) < 1e-5, "crop: all of it shows when it fits")
let movedAside = cut(PictureLayout(right: 0.05, up: -0.1))
check(abs(shapeArea(movedAside) - 0.15 * 0.2) < 1e-5, "crop: only the part on the page shows")
check(abs(movedAside.map(\.x).max()! - 0.05) < 1e-5 && abs(movedAside.map(\.y).min()! + 0.05) < 1e-5, "crop: the right sides are cut")
let turned = PictureLayout(right: 0.03, up: 0.02, rotation: 0.6)
let turnedPart = cut(turned, size: (0.3, 0.4))
check(shapeArea(turnedPart) > 0.03 && turnedPart.allSatisfy { corner in
    let x = corner.x * Float(cos(0.6)) - corner.y * Float(sin(0.6)) + 0.03
    let y = corner.x * Float(sin(0.6)) + corner.y * Float(cos(0.6)) + 0.02
    return abs(x) < 0.1001 && abs(y) < 0.1501 && abs(corner.x) < 0.1501 && abs(corner.y) < 0.2001
}, "crop: a turned picture stays on the page, too")
check(cut(PictureLayout(right: 0.5)).isEmpty, "crop: nothing shows beside the page")
var draggedAway = PictureLayout(right: 0.5, up: -0.9)
draggedAway.keepOnPage(width: 0.2, height: 0.3)
check(draggedAway.right == 0.1 && draggedAway.up == -0.15 && !cut(draggedAway).isEmpty, "crop: a picture can't be dragged off the page")

// An edge that seems lifted without a hand, or that never moves, is measured again.
func looksUntilDoubt(isAlone: Bool, moves: Float) -> Int? {
    var watch = LiftWatch()
    return (0..<150).first { look in
        let height = 0.02 + moves * sin(Float(look) * 0.3)
        return watch.isDoubtful([[Float]](repeating: [Float](repeating: height, count: 40), count: 4), time: Double(look) / 15, isAlone: isAlone)
    }
}
check(looksUntilDoubt(isAlone: false, moves: 0.01) == nil, "lift: an edge moved by a hand stays lifted")
check((14...16).contains(looksUntilDoubt(isAlone: true, moves: 0.01) ?? 0), "lift: without a hand it's doubted after a second")
check((44...46).contains(looksUntilDoubt(isAlone: false, moves: 0.0005) ?? 0), "lift: one that never moves is doubted after 3 seconds")

// A folded corner is cut out of the picture, and a lifted edge bends it.
func shownArea(_ shape: PictureShape) -> Float {
    stride(from: 0, to: shape.triangles.count, by: 3).reduce(0) { sum, i in
        sum + shapeArea((0..<3).map { shape.corners[Int(shape.triangles[i + $0])] })
    }
}
func onPage(_ layout: PictureLayout, _ bend: PageBend) -> PictureShape {
    layout.shapeOnPage(width: 0.2, height: 0.3, pictureSize: (0.2, 0.3), bend: bend)
}
check(onPage(PictureLayout(), PageBend()).triangles.count == 6, "bend: a flat page needs two triangles")
for corner in 0..<4 {
    let bend = PageBend(folds: [PageBend.Fold(corner: corner, alongNext: 0.06, alongPrevious: 0.05)])
    // The corner is gone, and it hides as much again where it lies now.
    let area = shownArea(onPage(PictureLayout(), bend))
    check(abs(area - (0.06 - 0.003)) < 2e-5, "fold: corner \(corner) leaves \(area)")
}
let foldAside = PageBend(folds: [PageBend.Fold(corner: 2, alongNext: 0.06, alongPrevious: 0.05)])
let turnedByHalf = onPage(PictureLayout(rotation: .pi), foldAside)
check(abs(shownArea(turnedByHalf) - 0.057) < 2e-5 && !turnedByHalf.corners.contains { $0.x < -0.099 && $0.y > 0.149 },
      "fold: the paper's corner is cut out, not the picture's")
// The lower edge is lifted on the right, by up to 4 cm.
var liftOffsets = [[Float]](repeating: [Float](repeating: 0, count: PageBend.places), count: 4)
liftOffsets[2] = (0..<PageBend.places).map { max(0, 1 - Float($0) / 30) * -0.04 }
let liftBend = PageBend(offsets: liftOffsets)
let bentShape = onPage(PictureLayout(), liftBend)
func drawnAt(_ spot: SIMD2<Float>) -> SIMD2<Float>? {
    zip(bentShape.spots, bentShape.corners).first { abs($0.0.x - spot.x) < 1e-4 && abs($0.0.y - spot.y) < 1e-4 }?.1
}
check(abs((drawnAt([0.1, -0.15])?.y ?? 9) + 0.11) < 0.003, "lift: the lifted corner is drawn 4 cm higher")
check(drawnAt([-0.1, -0.15]) == [-0.1, -0.15] && drawnAt([0, 0.15]) == [0, 0.15], "lift: the rest stays")
check(zip(bentShape.spots, bentShape.corners).allSatisfy { abs($0.x - $1.x) < 0.041 && $1.y >= $0.y - 1e-5 }, "lift: nothing else moves away")

// Reports stay when the app is closed.
let reportFolder = FileManager.default.temporaryDirectory.appendingPathComponent("reports-\(UUID())")
let firstStart = Date(timeIntervalSince1970: 1_000_000.4)
var keeper = ReportKeeper(folder: reportFolder)
keeper.keep(startedAt: firstStart, length: 5, isLast: true) { Data("short".utf8) }
keeper.keep(startedAt: firstStart, length: 25, isLast: true) { Data("one".utf8) }
keeper.keep(startedAt: firstStart, length: 600, isLast: true) { Data("two".utf8) }
check(keeper.earlier.isEmpty, "reports: the running one isn't an earlier one")
keeper = ReportKeeper(folder: reportFolder) // The app was closed.
check(keeper.earlier.count == 1 && (try? Data(contentsOf: keeper.earlier[0].file)) == Data("two".utf8), "reports: the last state is kept")
for i in 1...7 { keeper.keep(startedAt: firstStart + Double(i) * 1000, length: 30, isLast: true) { Data("x".utf8) } }
check(ReportKeeper(folder: reportFolder).earlier.count == ReportKeeper.mostReports, "reports: only the latest are kept")
try? FileManager.default.removeItem(at: reportFolder)

// Recordings are kept when a new one starts or the app closes.
let recordingFolder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-\(UUID().uuidString)")
for i in 1...8 {
    let video = FileManager.default.temporaryDirectory.appendingPathComponent(i == 8 ? "time-lapse-\(i).mp4" : "test-clip-\(i).mp4")
    try Data("video \(i)".utf8).write(to: video)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i) * 1000)], ofItemAtPath: video.path)
    let kept = RecordingKeeper(folder: recordingFolder).keep(video)
    check((try? Data(contentsOf: kept)) == Data("video \(i)".utf8) && !FileManager.default.fileExists(atPath: video.path), "recordings: \(i) is kept")
}
let keptRecordings = RecordingKeeper(folder: recordingFolder).saved
check(keptRecordings.map(\.file.lastPathComponent) == ["time-lapse-8.mp4"] + (3...7).reversed().map { "test-clip-\($0).mp4" }
    && keptRecordings[0].isTimeLapse && !keptRecordings[1].isTimeLapse, "recordings: the latest \(RecordingKeeper.mostRecordings), newest first")
try? FileManager.default.removeItem(at: recordingFolder)

// The room's points in a clip.
var pointNotes = TestClip.PointNotes()
let firstPoints = pointNotes.changes(in: [(900, Vector(1, 2, 3)), (901, Vector(0, 0.12345, 0))], at: 0)
check(firstPoints?.ids == [0, 1] && firstPoints?.points == [1, 2, 3, 0, 0.123, 0], "room: new points are written in millimetres")
check(pointNotes.changes(in: [(900, Vector(1.005, 2, 3))], at: 0.5) == nil, "room: a point that hardly moved isn't")
let laterPoints = pointNotes.changes(in: [(900, Vector(1.02, 2, 3)), (77, Vector(5, 5, 5))], at: 1)
check(laterPoints?.ids == [0, 2] && laterPoints?.points.count == 6, "room: a point keeps its number")
var fullClip = TestClip(device: "", picture: "", startInReport: 0)
var manyNotes = TestClip.PointNotes()
var looks: [TestClip.Points] = []
for look in 0..<60 {
    var seen: [(id: UInt64, place: Vector)] = []
    for i in 0..<400 { seen.append((UInt64(look * 400 + i), Vector(-1.234, 0.567, Float(i) * 0.0123))) }
    if let changes = manyNotes.changes(in: seen, at: Double(look) / 2) { looks.append(changes) }
}
fullClip.cloud = looks
let roomBytes = try JSONEncoder().encode(fullClip).count
check(roomBytes < 1_500_000, "room: 400 new points at every look are \(roomBytes / 1000) KB")

exit(failures == 0 ? 0 : 1)
