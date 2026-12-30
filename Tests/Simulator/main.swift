// Plays many random drawing sessions in a make-believe room and measures how
// far the picture is from the paper. A session has its own paper, table, light,
// hand, phone and push. The same number always gives the same session.
// Run from the repository folder, for sessions 0 to 19:
//   swiftc -O App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,PageOutlineShape,PageBend,PrintMemory,Steadier,PageSearch,PageFitter,PageScan,WallTracker,PageTracker}.swift Tests/Simulator/{Session,Film,main}.swift -o /tmp/simulator && /tmp/simulator 0 20
// Add --looks to see every single look, and --minutes to draw for two minutes
// instead of eight seconds. Small errors that add up only show then.
// --hard plays in dim light with other sheets on the table, longer pushes,
// and looks away.
// --fold folds a corner over, --lift bends one up.
// --tape has tape on all corners, and every other page is found too short.
// Vision isn't simulated, so the app has one more way to find the page.

import Foundation

var hasFailed = false
let numbers = CommandLine.arguments.dropFirst().compactMap { Int($0) }
let first = numbers.first ?? 0
let count = numbers.count > 1 ? numbers[1] : 20
let showsLooks = CommandLine.arguments.contains("--looks")
let isHard = CommandLine.arguments.contains("--hard")
let secondsOfDrawing = CommandLine.arguments.contains("--minutes") ? 120 : 8

for number in first..<(first + count) {
    var session = Session(number: number, isHard: isHard)
    if CommandLine.arguments.contains("--fold") || CommandLine.arguments.contains("--lift") {
        var dice = Dice(state: UInt64(number) + 99)
        session.cornerChange = Corner(side: SIMD2(dice.chance(0.5) ? 1 : -1, dice.chance(0.5) ? 1 : -1))
        if CommandLine.arguments.contains("--fold") {
            session.cornerChange?.folded = dice.between(0.02, 0.07)
        } else {
            session.cornerChange?.lifted = dice.between(-0.01, 0.01)
        }
    }
    if CommandLine.arguments.contains("--tape") {
        var dice = Dice(state: UInt64(number) + 199)
        let brightness: Float = dice.chance(0.5) ? dice.between(70, 130) : dice.between(150, 210)
        session.room.tape = (0..<4).map { _ in (brightness, dice.between(0.025, 0.05)) }
        if number % 2 == 1 { session.missingAtStart = dice.between(0.1, 0.2) }
    }
    let result = session.play(showsLooks: showsLooks)
    print(result.line)
    fflush(stdout)
    if result.isBad { hasFailed = true }
}
exit(hasFailed ? 1 : 0)
