// Follows the page in a real recording and reports how far off it is.
// The camera's place comes from the known page corners in every picture, since
// a recording has no ARKit data. It stands in for ARKit, so this tests the
// edge finding on real paper, light and hands, not ARKit itself.
//
//   clip <gray frames> <width> <height> <corners file> <page width mm> <page height mm>
//
// The corners file has one line per picture: 8 numbers, clockwise from the top left.

import Foundation

let arguments = CommandLine.arguments
let width = Int(arguments[2])!
let height = Int(arguments[3])!
let pageWidth = Float(arguments[5])! / 1000
let pageHeight = Float(arguments[6])! / 1000
let frames = try Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .alwaysMapped)
let cornerLines = try String(contentsOfFile: arguments[4], encoding: .utf8).split(separator: "\n")

let truth = Page(
    pose: PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1)),
    width: pageWidth, height: pageHeight
)

var tracker = PageTracker()
var errors: [Float] = []
var times: [Double] = []
var holding = 0
var cornerLog = ""

for (index, line) in cornerLines.enumerated() {
    let numbers = line.split(separator: " ").compactMap { Float($0) }
    guard numbers.count == 10, numbers[0].isFinite else { continue }

    // The last number is the focal length, the ninth is unused.
    let corners = (0..<4).map { Pixel(numbers[$0 * 2], numbers[$0 * 2 + 1]) }
    let view = CameraView(
        drawing: truth, at: corners, focalLength: numbers[9],
        opticalCenter: Pixel(Float(width) / 2, Float(height) / 2)
    )

    frames.withUnsafeBytes { bytes in
        let start = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + index * width * height
        let image = GrayImage(pixels: start, width: width, height: height, bytesPerRow: width)
        if tracker.page == nil {
            var rough = truth
            rough.pose.center += Vector(0.005, -0.006, 0)
            rough.width *= 1.03
            _ = tracker.start(with: rough, image: image, camera: view)
        } else {
            let before = Date()
            tracker.follow(image: image, camera: view, time: Double(index) / 10)
            times.append(Date().timeIntervalSince(before) * 1000)
        }
    }
    guard let page = tracker.page else { continue }

    if tracker.status == .holding { holding += 1 }
    errors.append(page.largestCornerDistance(to: truth) * 1000)
    if let output = ProcessInfo.processInfo.environment["CORNERS"] {
        // Save the corners and the edge points, to draw them on the picture.
        let points = (page.corners.compactMap(view.pixel) + tracker.sides.flatMap(\.points))
            .map { "\($0.x),\($0.y)" }.joined(separator: " ")
        cornerLog += "\(index) \(points)\n"
        try? cornerLog.write(toFile: output, atomically: false, encoding: .utf8)
    }
    if index % 10 == 0 {
        let sides = tracker.sides.map { String($0.points.count) }.joined(separator: "/")
        print(String(format: "%3d  %5.1f mm  %@  sides %@  size %.1f x %.1f  shift %.1f", index, errors.last!,
                     tracker.status.rawValue, sides, page.width * 1000, page.height * 1000, tracker.lastShift * 1000))
    }
}

let sorted = errors.sorted()
guard !sorted.isEmpty else {
    print("the page was never found")
    exit(1)
}
times.sort()
print(String(format: "worst corner: typical %.1f mm, 95%% under %.1f mm, most %.1f mm; %d pictures, %d held; measured: %@; %.1f ms a look",
             sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted.last!, sorted.count, holding,
             tracker.isMeasured ? "yes" : "no", times[times.count / 2]))
