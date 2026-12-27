// Runs the hand mask on a real recording and saves pictures of the result.
//
//   mask <nv12 frames> <width> <height> <corners file> <page width mm> <page height mm> <output folder>
//
// The files are the same as for Tests/Clip, but in colour (ffmpeg -pix_fmt nv12).

import Foundation

let arguments = CommandLine.arguments
let width = Int(arguments[2])!
let height = Int(arguments[3])!
let frames = try Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .alwaysMapped)
let lines = try String(contentsOfFile: arguments[4], encoding: .utf8).split(separator: "\n")
let output = arguments[7]
let truth = Page(
    pose: PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1)),
    width: Float(arguments[5])! / 1000, height: Float(arguments[6])! / 1000
)

var mask = HandMask()
var times: [Double] = []
var shares: [String] = []

for (index, line) in lines.enumerated() {
    let numbers = line.split(separator: " ").compactMap { Float($0) }
    guard numbers.count == 10, numbers[0].isFinite else { continue }
    let corners = (0..<4).map { Pixel(numbers[$0 * 2], numbers[$0 * 2 + 1]) }
    let camera = CameraView(
        drawing: truth, at: corners, focalLength: numbers[9],
        opticalCenter: Pixel(Float(width) / 2, Float(height) / 2)
    )

    frames.withUnsafeBytes { bytes in
        let start = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + index * width * height * 3 / 2
        let image = ColorImage(
            gray: GrayImage(pixels: start, width: width, height: height, bytesPerRow: width),
            colors: start + width * height, colorBytesPerRow: width
        )
        let before = Date()
        mask.update(page: truth, image: image, camera: camera, time: Double(index) / 10)
        times.append(Date().timeIntervalSince(before) * 1000)
    }
    shares.append("\(Int(mask.coveredShare * 100))")
    if index % 10 == 0 {
        let bytes = mask.isCovered.map { $0 ? UInt8(255) : 0 }
        try Data(bytes).write(to: URL(fileURLWithPath: "\(output)/\(index).mask"))
    }
}
times.sort()
print("covered %: \(shares.joined(separator: " "))")
print("typical time: \(times[times.count / 2]) ms")
