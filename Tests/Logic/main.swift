// Checks the parts that don't need an iPhone: the placing maths and the report.
// Run from the repository folder:
//   swiftc App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,PageTracker,HandMask,PictureLayout,TestReport}.swift Tests/Logic/main.swift -o /tmp/logic && /tmp/logic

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
    return mask.pixels[Int(y * Float(mask.height - 1)) * MaskPicture.width + Int(x * Float(MaskPicture.width - 1))]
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
let softRow = softMask.pixels[(softMask.height / 2 * MaskPicture.width)..<((softMask.height / 2 + 1) * MaskPicture.width)]
check(softRow.filter { $0 > 5 && $0 < 250 }.count >= 3, "mask: the edge fades")

// The hand with its pen. Seen straight from above, 0.5 mm in every pixel.
struct Paint { var y: UInt8; var blue: UInt8; var red: UInt8 }
let bare = Paint(y: 180, blue: 120, red: 134)
let skin = Paint(y: 120, blue: 108, red: 156)
let shade = Paint(y: 95, blue: 122, red: 133)
let penBlue = Paint(y: 50, blue: 150, red: 118)
/// Paints a page of 21.6 x 28.8 cm. The place is given in centimetres from its top left corner.
func handLook(_ mask: inout HandAndPen, time: Double, people: (Float, Float) -> Bool, paint: (Float, Float) -> Paint) {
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
    let squares = (0..<HandMask.rows * HandMask.columns).map {
        people((Float($0 % HandMask.columns) + 0.5) / 5, (Float($0 / HandMask.columns) + 0.5) / 5)
    }
    gray.withUnsafeBufferPointer { grayBytes in
        colors.withUnsafeBufferPointer { colorBytes in
            let image = ColorImage(gray: GrayImage(pixels: grayBytes.baseAddress!, width: width, height: height, bytesPerRow: width),
                                   colors: colorBytes.baseAddress!, colorBytesPerRow: width)
            mask.update(page: page, image: image, camera: camera, people: squares, time: time)
        }
    }
}
func isIn(_ mask: [Bool], _ x: Float, _ y: Float) -> Bool { mask[Int(y * 5) * HandMask.columns + Int(x * 5)] }
func isHand(_ x: Float, _ y: Float) -> Bool { x > 12 && y > 12 && y < 20 }
/// Apple's detection also takes 1 cm of shadow around the hand.
func isSeen(_ x: Float, _ y: Float) -> Bool { x > 11 && y > 11 && y < 21 }
/// A pen in the hand, a drawn line, and a ruler that lies elsewhere.
func scene(_ x: Float, _ y: Float) -> Paint {
    if x > 8, x < 12.5, abs(y - 16) < 0.4 { return penBlue }
    if isHand(x, y) { return skin }
    if isSeen(x, y) { return shade }
    if x < 11, abs(y - 18) < 0.04 { return penBlue }
    if x < 3, y < 6 { return penBlue }
    return bare
}
var handMask = HandAndPen()
for i in 0..<20 { handLook(&handMask, time: Double(i) / 30, people: { _, _ in false }, paint: { _, _ in bare }) }
handLook(&handMask, time: 0.7, people: { _, _ in false }, paint: scene)
check(!handMask.isCovered.contains(true), "hand: nothing is hidden while Apple sees no hand")
handLook(&handMask, time: 0.73, people: isSeen, paint: scene)
check(isIn(handMask.isCovered, 16, 16), "hand: it's in the mask")
check(isIn(handMask.isCovered, 9, 16) && isIn(handMask.isAdded, 9, 16), "hand: its pen is in the mask")
check(!isIn(handMask.isCovered, 16, 11.5) && isIn(handMask.isShadow, 16, 11.5), "hand: its shadow isn't")
check(!isIn(handMask.isCovered, 1, 3), "hand: a ruler that doesn't touch it isn't")
check(!isIn(handMask.isCovered, 5, 18), "hand: a drawn line isn't")
handLook(&handMask, time: 0.8, people: { _, _ in false }, paint: scene)
check(isIn(handMask.isCovered, 9, 16), "hand: the mask stays when Apple misses a picture")
for i in 0..<10 { handLook(&handMask, time: 0.85 + Double(i) / 30, people: { _, _ in false }, paint: scene) }
check(!handMask.isCovered.contains(true), "hand: the mask is gone soon after the hand")
handLook(&handMask, time: 1.2, people: isSeen, paint: scene)
check(isIn(handMask.isCovered, 9, 16), "hand: a pen isn't learned in a moment without a hand")
// Wood in the colour of skin: then Apple's hand stays as it is.
handMask = HandAndPen()
let wood = Paint(y: 130, blue: 109, red: 155)
for i in 0..<20 { handLook(&handMask, time: Double(i) / 30, people: { _, _ in false }, paint: { _, _ in wood }) }
handLook(&handMask, time: 1, people: isSeen) { x, y in isHand(x, y) ? skin : wood }
check(zip(handMask.isCovered, (0..<HandMask.rows * HandMask.columns).map {
    isSeen((Float($0 % HandMask.columns) + 0.5) / 5, (Float($0 / HandMask.columns) + 0.5) / 5)
}).allSatisfy { $0 == $1 }, "hand: on wood like skin, Apple's hand is kept whole")

// Apple's hand in a test clip.
let someSquares = (0..<HandMask.rows * HandMask.columns).map { $0 % 7 == 0 || $0 % 11 == 3 }
check(TestClip.unpacked(TestClip.packed(someSquares), count: someSquares.count) == someSquares, "clip: the hand comes out as it went in")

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

exit(failures == 0 ? 0 : 1)
