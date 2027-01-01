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
/// The paper's true size, to compare with. Letter unless another one is given.
let trueWidth = arguments.count > 5 ? Float(arguments[4])! / 1000 : 0.2159
let trueHeight = arguments.count > 5 ? Float(arguments[5])! / 1000 : 0.2794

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

/// Whether the phone had measured the page before the clip began.
let wasMeasured: Bool = {
    let events = clip.report.components(separatedBy: "\n")
    guard let start = events.lastIndex(where: { $0.hasSuffix("test clip started") }) else { return false }
    let found = events[..<start].lastIndex { $0.contains("page found") } ?? 0
    return events[found..<start].contains { $0.contains("page measured") }
}()

/// Whether the page needs the faint edges. The app doesn't record that.
let isSensitive = ProcessInfo.processInfo.environment["SENSITIVE"] != nil
let fitter = {
    var fitter = PageFitter()
    fitter.finder.isSensitive = isSensitive
    return fitter
}()
var tracker = PageTracker()
var log = ""
var bentGrids = ""
var searchTimes: [Double] = []
var followTimes: [Double] = []
var bentLooks = 0
var sidesSaved: Set<PageScan.Zone> = []

/// LOOKS=2,1 only looks at every second picture, beginning with number 1. A busy
/// phone skips pictures, too, and in a fast push it matters which ones.
let looks = ProcessInfo.processInfo.environment["LOOKS"]?.split(separator: ",").compactMap { Int($0) } ?? [1, 0]

for (index, picture) in clip.pictures.enumerated() where picture.anchor != nil && picture.page != nil {
    if index % looks[0] != looks[1] { continue }
    let view = camera(of: picture)
    let recorded = recordedPage(of: picture)
    frames.withUnsafeBytes { bytes in
        let start = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + index * width * height
        let image = GrayImage(pixels: start, width: width, height: height, bytesPerRow: width)

        if tracker.page == nil, wasMeasured {
            tracker = PageTracker(knownPage: recorded, isSensitive: isSensitive)
        } else if tracker.page == nil {
            // Rough corners, as Vision finds them on the phone.
            var rough = recorded
            rough.width = trueWidth * 0.99
            rough.height = trueHeight * 0.98
            // The recorded page may end at a line printed below the upper edge.
            rough.pose.center += rough.pose.up * ((trueHeight - recorded.height) / 2)
            rough.pose.center += Vector(0.004, -0.005, 0)
            // As short or wrong as the phone had it, to see whether it recovers.
            if ProcessInfo.processInfo.environment["AS_RECORDED"] != nil { rough = recorded }
            _ = tracker.start(with: rough, image: image, camera: view)
        }
        guard tracker.page != nil else { return }
        // The app asks ARKit for the plane on the line of sight. Here it's the newest level one.
        if let plane = clip.planes?.last(where: { $0.time <= picture.time && $0.transform?.count == 16 }),
           let table = plane.transform.map({ $0.map(Float.init) }), let anchor = picture.anchor, table[5] > 0.9 {
            func turned(_ direction: Vector) -> Vector { Vector((0..<3).map { dot(direction, column($0, of: anchor)) }) }
            let pose = PicturePose(
                center: turned(column(3, of: table) - column(3, of: anchor)), right: turned(column(0, of: table)),
                up: turned(-column(2, of: table)), normal: turned(column(1, of: table))
            )
            if tracker.lay(on: pose, image: image, camera: view, time: picture.time) {
                print("laid on the table at \(picture.time) s, now \(tracker.page!.width) x \(tracker.page!.height)")
            }
        }
        var before = Date()
        tracker.follow(image: image, camera: view, time: picture.time, isTouched: picture.handShare > 0.004,
                       hand: picture.handShare < 0.7 ? picture.people.map { TestClip.unpacked($0, count: HandMask.columns * HandMask.rows) } : nil)
        if !tracker.bend.isFlat { bentLooks += 1 }
        followTimes.append(Date().timeIntervalSince(before) * 1000)

        var reference = tracker.page!
        reference.width = trueWidth
        reference.height = trueHeight

        // The best place on the whole table, no matter where the page was.
        before = Date()
        let found = fitter.search(for: reference, image: image, camera: view)
        searchTimes.append(Date().timeIntervalSince(before) * 1000)

        let page = tracker.page!
        func text(_ page: Page?) -> String {
            page.map { $0.corners.compactMap(view.pixel).map { "\($0.x),\($0.y)" }.joined(separator: " ") } ?? "-"
        }
        log += "\(index);\(picture.time);\(text(recorded));\(text(page));\(text(found?.page))\n"
        // How the picture is bent and cropped: a grid, and what a fold hides.
        if index % 5 == 0 {
            var lines: [String] = []
            for i in 0..<18 {
                lines.append((0...16).compactMap { step -> String? in
                    let a = Float(i % 9) / 8 - 0.5, b = Float(step) / 16 - 0.5
                    var spot = i < 9 ? SIMD2(a * page.width, b * page.height) : SIMD2(b * page.width, a * page.height)
                    spot += tracker.bend.shift(at: spot, width: page.width, height: page.height)
                    return view.pixel(of: page.point(spot)).map { "\($0.x),\($0.y)" }
                }.joined(separator: " "))
            }
            for fold in tracker.bend.folds {
                let shape = PageBend.shape(of: fold, width: page.width, height: page.height)
                lines.append("F " + shape.compactMap { view.pixel(of: page.point($0)) }.map { "\($0.x),\($0.y)" }.joined(separator: " "))
            }
            bentGrids += "\(index);" + lines.joined(separator: ";") + "\n"
        }
        for zone in tracker.scan.state.doneZones.subtracting(sidesSaved) {
            print(String(format: "%5.2f s  side saved: %@", picture.time, zone.rawValue))
        }
        sidesSaved = tracker.scan.state.doneZones
        let seen = tracker.sides.map { String($0.points.count) }.joined(separator: "/")
        print(String(
            format: "%3d %5.2f s %@ %.0fx%.0f  phone %5.1f mm (%@)  now %5.1f mm (%@, %@, shift %.1f)  found %@",
            index, picture.time, tracker.isMeasured ? "measured" : "\(tracker.scan.viewCount) views",
            page.width * 1000, page.height * 1000,
            found.map { millimetres(recorded, $0.page, in: view) } ?? .nan, picture.pageStatus ?? "",
            found.map { millimetres(page, $0.page, in: view) } ?? .nan, tracker.status.rawValue, seen, tracker.lastShift * 1000,
            found.map { "\($0.points) points, \($0.mismatch) px" } ?? "nothing"
        ))
    }
}
if arguments.count > 3 {
    try log.write(toFile: arguments[3], atomically: false, encoding: .utf8)
    try bentGrids.write(toFile: arguments[3] + ".bend", atomically: false, encoding: .utf8)
}
followTimes.sort()
searchTimes.sort()
print("size \(tracker.page!.width) x \(tracker.page!.height)")
print("saved sides: \(tracker.scan.state.doneZones.map(\.rawValue).sorted())")
print("bent or folded: \(bentLooks) of \(followTimes.count) looks")
print("ms: follow \(followTimes[followTimes.count / 2]), at most \(followTimes.last!); search \(searchTimes[searchTimes.count / 2])")
