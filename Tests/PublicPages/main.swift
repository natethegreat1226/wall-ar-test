// Follows real sheets of paper in public recordings: SmartDoc 2015, challenge 1
// (CC BY 4.0, https://zenodo.org/records/1230218). The recordings aren't part
// of this repository.
// cameras.py works out where the camera was from the marked corners, and
// sends the pictures. See there for how to run it.

import Foundation

let width = 1920
let height = 1080

let lines = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n")
let name = CommandLine.arguments[2]
var pixels = [UInt8](repeating: 0, count: width * height)
var tracker = PageTracker()
var errors: [Float] = []
var held = 0
var isLost = false

/// A little of what ARKit gets wrong.
var seed: UInt32 = 7
func small() -> Float {
    seed = seed &* 1_664_525 &+ 1_013_904_223
    return (Float(seed >> 16) / 65_535 - 0.5) * 0.0006
}

let truth = Page(
    pose: PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 0, -1), normal: Vector(0, 1, 0)),
    width: 0.21, height: 0.297
)

for (index, line) in lines.enumerated() {
    let n = line.split(separator: " ").map { Float($0)! }
    guard fread(&pixels, 1, pixels.count, stdin) == pixels.count else { break }

    func vector(_ i: Int) -> Vector { Vector(n[i], n[i + 1], n[i + 2]) }
    let real = CameraView(
        position: vector(0), right: vector(3), down: vector(6), forward: vector(9),
        focalLength: Pixel(n[12], n[12]), opticalCenter: Pixel(960, 540)
    )
    var seen = real
    seen.position += Vector(small(), small(), small())

    pixels.withUnsafeBufferPointer {
        let image = GrayImage(pixels: $0.baseAddress!, width: width, height: height, bytesPerRow: width)
        if tracker.page == nil {
            var rough = truth
            rough.pose = Shift(right: 0.004, up: -0.003, turn: 0.015).applied(to: rough.pose)
            rough.width *= 1.02
            _ = tracker.start(with: rough, image: image, camera: seen)
        } else {
            tracker.follow(image: image, camera: seen, time: n[13].isFinite ? Double(n[13]) : Double(index) * 0.1)
        }
    }
    guard let page = tracker.page else { continue }
    if tracker.status == .holding { held += 1 }
    let size = length(real.position) / n[12] * 1000
    let shown = page.corners.compactMap { seen.pixel(of: $0) }
    let marked = (0..<4).map { Pixel(n[14 + $0 * 2], n[15 + $0 * 2]) }
    guard shown.count == 4 else { continue }
    errors.append((0..<4).map { turn in
        (0..<4).map { corner -> Float in
            let d = shown[(corner + turn) % 4] - marked[corner]
            return (d * d).sum().squareRoot() * size
        }.max()!
    }.min()!)
}

errors.sort()
if errors.isEmpty {
    print("\(name) NOT FOUND in \(lines.count) pictures")
} else {
    print(String(
        format: "%@ typical %.1f, 95%% under %.1f, most %.1f mm, %d of %d pictures followed, %d held, size %.1f x %.1f mm",
        name, errors[errors.count / 2], errors[errors.count * 95 / 100], errors.last!, errors.count, lines.count, held,
        tracker.page!.width * 1000, tracker.page!.height * 1000
    ))
}
