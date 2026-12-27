// Checks the parts that don't need an iPhone: the placing maths and the report.
// Run from the repository folder:
//   swiftc App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,PageTracker,TestReport}.swift Tests/Logic/main.swift -o /tmp/logic && /tmp/logic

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

exit(failures == 0 ? 0 : 1)
