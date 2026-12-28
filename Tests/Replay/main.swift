// Replays a test clip from the app: the real camera pictures with ARKit's real
// idea of where the phone was.
//
//   Tests/Clip/read-clip.py clip.mp4 clip.json
//   ffmpeg -noautorotate -i clip.mp4 -fps_mode passthrough -pix_fmt gray -f rawvideo clip.gray
//   replay clip.json clip.gray
//
// On the phone, Apple's Vision library also helps to find a moved page. It
// doesn't run here, so this is the harder case.

import Foundation

let arguments = CommandLine.arguments
let clip = try JSONDecoder().decode(TestClip.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
let frames = try Data(contentsOf: URL(fileURLWithPath: arguments[2]), options: .alwaysMapped)
let width = 1920
let height = 1440

/// Column `index` of a 4 x 4 matrix.
func column(_ index: Int, of matrix: [Float]) -> Vector {
    Vector(matrix[index * 4], matrix[index * 4 + 1], matrix[index * 4 + 2])
}

/// Where the camera was, seen from the page's anchor.
func camera(of picture: TestClip.Picture) -> CameraView {
    let anchor = picture.anchor!
    func turned(_ direction: Vector) -> Vector {
        Vector((0..<3).map { dot(direction, column($0, of: anchor)) })
    }
    return CameraView(
        position: turned(column(3, of: picture.camera) - column(3, of: anchor)),
        right: turned(column(0, of: picture.camera)),
        down: turned(-column(1, of: picture.camera)),
        forward: turned(-column(2, of: picture.camera)),
        focalLength: Pixel(picture.lens[0], picture.lens[1]),
        opticalCenter: Pixel(picture.lens[2], picture.lens[3])
    )
}

/// The page as the app had it at that moment.
func recordedPage(of picture: TestClip.Picture) -> Page {
    let board = picture.board!
    return Page(
        pose: PicturePose(
            center: column(3, of: board), right: column(0, of: board),
            up: column(1, of: board), normal: column(2, of: board)
        ),
        width: picture.page![0], height: picture.page![1]
    )
}

/// How far apart two pages look in the picture, as millimetres on the paper.
func millimetres(_ a: Page, _ b: Page, in view: CameraView) -> Float {
    let distances = zip(a.corners, b.corners).compactMap { a, b -> Float? in
        guard let a = view.pixel(of: a), let b = view.pixel(of: b) else { return nil }
        return ((a - b) * (a - b)).sum().squareRoot()
    }
    return (distances.max() ?? .nan) / view.pixelsPerMetre(at: b.pose.center) * 1000
}

var tracker = PageTracker()
var log = ""
var searchTimes: [Double] = []
var followTimes: [Double] = []

for (index, picture) in clip.pictures.enumerated() where picture.anchor != nil && picture.page != nil {
    let view = camera(of: picture)
    let recorded = recordedPage(of: picture)
    frames.withUnsafeBytes { bytes in
        let start = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + index * width * height
        let image = GrayImage(pixels: start, width: width, height: height, bytesPerRow: width)

        if tracker.page == nil {
            tracker = PageTracker(knownPage: recorded)
        }
        var before = Date()
        tracker.follow(image: image, camera: view, time: picture.time)
        followTimes.append(Date().timeIntervalSince(before) * 1000)

        // The best place on the whole table, no matter where the page was.
        before = Date()
        let found = tracker.search(from: recorded, image: image, camera: view)
        searchTimes.append(Date().timeIntervalSince(before) * 1000)

        let page = tracker.page!
        func text(_ page: Page?) -> String {
            page.map { $0.corners.compactMap(view.pixel).map { "\($0.x),\($0.y)" }.joined(separator: " ") } ?? "-"
        }
        log += "\(index);\(picture.time);\(text(recorded));\(text(page));\(text(found?.page))\n"
        let seen = tracker.sides.map { String($0.points.count) }.joined(separator: "/")
        print(String(
            format: "%3d %5.2f s  phone %5.1f mm (%@)  now %5.1f mm (%@, %@, shift %.1f)  found %@",
            index, picture.time,
            found.map { millimetres(recorded, $0.page, in: view) } ?? .nan, picture.pageStatus ?? "",
            found.map { millimetres(page, $0.page, in: view) } ?? .nan, tracker.status.rawValue, seen, tracker.lastShift * 1000,
            found.map { "\($0.points) points, \($0.mismatch) px" } ?? "nothing"
        ))
    }
}
if arguments.count > 3 {
    try log.write(toFile: arguments[3], atomically: false, encoding: .utf8)
}
followTimes.sort()
searchTimes.sort()
print("size \(tracker.page!.width) x \(tracker.page!.height)")
print("ms: follow \(followTimes[followTimes.count / 2]), at most \(followTimes.last!); search \(searchTimes[searchTimes.count / 2])")
