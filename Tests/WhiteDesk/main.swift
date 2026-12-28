// White paper on a white table and on a brighter one, filmed from 80 cm like a phone in a hand. The
// page must stay calm, and get the right size.
// Run from the repository folder with Tests/run-linux.sh.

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

/// ARKit knows the phone's place to about half a millimetre.
func withSmallError(_ camera: CameraView) -> CameraView {
    var result = camera
    result.position += Vector(noise.next(), noise.next(), noise.next()) * 0.00015
    return result
}

/// How far apart the corners are on the phone's screen, in metres on the page.
/// This is what matters for tracing.
func seenDistance(_ page: Page, _ truth: Page, from camera: CameraView) -> Float {
    zip(page.corners, truth.corners).map { corner, trueCorner in
        guard let a = camera.pixel(of: corner), let b = camera.pixel(of: trueCorner) else { return .infinity }
        return ((a - b) * (a - b)).sum().squareRoot() / camera.pixelsPerMetre(at: trueCorner)
    }.max() ?? .infinity
}

for desk in [Desk.white, .wood, .bright] {
    var truth = pageOnDesk(turn: 8)
    (truth.width, truth.height) = (0.2159, 0.2794) // Letter
    var tracker = PageTracker()

    var rough = truth
    rough.pose.center += Vector(0.004, 0, -0.005)
    rough.width *= 1.03
    let first = camera(angleAround: 0, height: 0.52, distance: 0.45)
    let wasFound = withImage(film(truth, first, on: desk)) { tracker.start(with: rough, image: $0, camera: first) }
    check(wasFound, "\(desk) table: found")

    var time = 0.0
    var flips = 0
    var held = 0
    var steps: [Float] = []
    var errors: [Float] = []
    var seenErrors: [Float] = []

    for look in 0..<90 {
        // Walk around for 3 seconds, then stand almost still.
        let angle = min(30, Float(look) * 0.75) + 0.3 * Float(sin(Double(look) / 5))
        let real = camera(angleAround: angle, height: 0.52, distance: 0.45)
        time += 0.066
        let before = tracker
        withImage(film(truth, real, on: desk)) {
            tracker.follow(image: $0, camera: withSmallError(real), time: time)
        }
        guard let page = tracker.page, let old = before.page else { continue }
        if tracker.status != before.status { flips += 1 }
        if tracker.status == .holding { held += 1 }
        if look > 45 {
            steps.append(page.largestCornerDistance(to: old) * 1000)
            errors.append(page.largestCornerDistance(to: truth) * 1000)
            seenErrors.append(seenDistance(page, truth, from: real) * 1000)
        }
    }
    steps.sort()
    errors.sort()
    seenErrors.sort()
    let page = tracker.page ?? truth
    let tremble = steps.isEmpty ? .infinity : steps[steps.count * 9 / 10]
    let error = errors.isEmpty ? .infinity : errors[errors.count * 9 / 10]
    print(String(format: "      size %.1f x %.1f mm, measured: %@, held %d of 90 looks",
                 page.width * 1000, page.height * 1000, tracker.isMeasured ? "yes" : "no", held))
    check(tremble < 0.15, "\(desk) table: moves at most \(tremble) mm between looks")
    check(flips <= 4, "\(desk) table: the status changes \(flips) times")
    let seenError = seenErrors.isEmpty ? .infinity : seenErrors[seenErrors.count * 9 / 10]
    check(seenError < 1, "\(desk) table: corners look \(seenError) mm off")
    // This includes the height of the table, which is harder to measure.
    check(error < 3, "\(desk) table: corners are \(error) mm off in the room")
}

exit(failures == 0 ? 0 : 1)
