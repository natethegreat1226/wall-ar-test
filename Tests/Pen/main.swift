// Runs the pen finding on a test clip and saves every result.
//
//   pen <clip.json> <frames.nv12> <people.gray> <output file>
//
// clip.json comes from Tests/Clip/read-clip.py. The frames are 960 x 720 in
// colour (ffmpeg -noautorotate -vf scale=960:720 -pix_fmt nv12). People is a
// 256 x 192 picture for every frame in the place of Apple's people detection,
// which isn't in the clips before version 19.

import Foundation

let arguments = CommandLine.arguments
let clip = try JSONDecoder().decode(TestClip.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
let frames = try Data(contentsOf: URL(fileURLWithPath: arguments[2]), options: .alwaysMapped)
let people = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
let (width, height) = (960, 720)

struct Place {
    var x, y, z, w: Vector
    init(_ n: [Float]) {
        x = Vector(n[0], n[1], n[2]); y = Vector(n[4], n[5], n[6]); z = Vector(n[8], n[9], n[10]); w = Vector(n[12], n[13], n[14])
    }
    func direction(_ v: Vector) -> Vector { x * v.x + y * v.y + z * v.z }
    func point(_ v: Vector) -> Vector { direction(v) + w }
}

var finder = PenFinder()
let showsBar = ProcessInfo.processInfo.environment["BAR"] != nil
var output = Data()
var clearness = Data()
var lastHand: [Bool] = []
var times: [Double] = []
for (index, picture) in clip.pictures.enumerated() {
    guard let anchor = picture.anchor.map(Place.init), let board = picture.board.map(Place.init),
          (index + 1) * width * height * 3 / 2 <= frames.count
    else {
        output += Data(count: HandMask.columns * HandMask.rows)
        clearness += Data(count: HandMask.columns * HandMask.rows)
        continue
    }
    let phone = Place(picture.camera)
    let camera = CameraView(
        position: phone.w, right: phone.x, down: -phone.y, forward: -phone.z,
        focalLength: Pixel(picture.lens[0], picture.lens[1]) / 2,
        opticalCenter: Pixel(picture.lens[2], picture.lens[3]) / 2
    )
    // On a wall the app watches a bit more than the picture.
    let area = picture.area
    let size = area.map { [$0[9], $0[10]] } ?? picture.page ?? [0.245, 0.245]
    let page = Page(
        pose: area.map { n in
            let right = Vector(n[3], n[4], n[5]), up = Vector(n[6], n[7], n[8])
            return PicturePose(
                center: anchor.point(Vector(n[0], n[1], n[2])), right: anchor.direction(right),
                up: anchor.direction(up), normal: anchor.direction(cross(right, up))
            )
        } ?? PicturePose(
            center: anchor.point(board.w), right: anchor.direction(board.x),
            up: anchor.direction(board.y), normal: anchor.direction(board.z)
        ), width: size[0], height: size[1]
    )
    frames.withUnsafeBytes { bytes in
        let start = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + index * width * height * 3 / 2
        let image = ColorImage(
            gray: GrayImage(pixels: start, width: width, height: height, bytesPerRow: width),
            colors: start + width * height, colorBytesPerRow: width
        )
        people.withUnsafeBytes { peopleBytes in
            let standIn = HandMask.squares(
                on: page,
                coveredIn: GrayImage(
                    pixels: peopleBytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + index * 256 * 192,
                    width: 256, height: 192, bytesPerRow: 256
                ),
                imageSize: Pixel(Float(width), Float(height)), camera: camera
            )
            // Clips from version 19 on have the real thing.
            let hand = picture.people.map { TestClip.unpacked($0, count: standIn.count) } ?? standIn
            lastHand = hand
            let before = Date()
            finder.update(page: page, image: image, camera: camera, people: hand, time: picture.time)
            times.append(Date().timeIntervalSince(before) * 1000)
        }
    }
    clearness += Data(finder.clearness.map { UInt8($0 * 255) })
    // 1 is the hand, 2 the pen, 3 what could have been a pen.
    output += Data((0..<HandMask.columns * HandMask.rows).map { square in
        let place = SIMD2(
            ((Float(square % HandMask.columns) + 0.5) / Float(HandMask.columns) - 0.5) * size[0],
            (0.5 - (Float(square / HandMask.columns) + 0.5) / Float(HandMask.rows)) * size[1]
        )
        // BAR shows the straight pen that was looked for, not the mask.
        if showsBar ? finder.pen.map({ $0.distance(to: place) < 0 }) ?? false : finder.cover[square] > 0.4 { return 2 }
        let hand = finder.correctedHand ?? lastHand
        return hand[square] ? 1 : finder.isCandidate[square] ? 3 : 0
    })
}
try output.write(to: URL(fileURLWithPath: arguments[4]))
// How clearly each square is a pen, to find causes.
if arguments.count > 5 { try clearness.write(to: URL(fileURLWithPath: arguments[5])) }
times.sort()
print("typical time \(times[times.count / 2]) ms, longest \(times.last!) ms")
