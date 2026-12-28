// Plays many random drawing sessions in a make-believe room and measures how
// far the picture is from the paper. A session has its own paper, table, light,
// hand, phone and push. The same number always gives the same session.
// Run from the repository folder, for sessions 0 to 19:
//   swiftc -O App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,Steadier,PageSearch,PageFitter,PageScan,WallTracker,PageTracker}.swift Tests/Simulator/{Session,Film,main}.swift -o /tmp/simulator && /tmp/simulator 0 20
// Add --looks to see every single look, and --minutes to draw for two minutes
// instead of eight seconds. Small errors that add up only show then.
// Vision isn't simulated, so the app has one more way to find the page.

import Foundation

var hasFailed = false
let numbers = CommandLine.arguments.dropFirst().compactMap { Int($0) }
let first = numbers.first ?? 0
let count = numbers.count > 1 ? numbers[1] : 20
let showsLooks = CommandLine.arguments.contains("--looks")
let secondsOfDrawing = CommandLine.arguments.contains("--minutes") ? 120 : 8

for number in first..<(first + count) {
    var session = Session(number: number)
    let result = session.play(showsLooks: showsLooks)
    print(result.line)
    fflush(stdout)
    if result.isBad { hasFailed = true }
}
exit(hasFailed ? 1 : 0)
