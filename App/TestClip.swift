import Foundation

/// What the app knew at every picture of a test clip. Together with the video,
/// this replays a problem on a computer exactly as it happened on the phone.
struct TestClip: Codable {
    struct Picture: Codable {
        /// Seconds since the clip began. The same time as in the video.
        var time: Double
        var tracking: String
        /// The phone's place in the room, 16 numbers column by column.
        var camera: [Float]
        /// Focal length and optical centre in pixels: x, y, x, y.
        var lens: [Float]
        /// Where the picture's anchor is, and the page or wall relative to it.
        var anchor: [Float]?
        var board: [Float]?
        /// The page's width and height in metres.
        var page: [Float]?
        var pageStatus: String?
        var handShare: Float
        /// Whether the picture could be seen, such as "shows" or "hidden".
        var pictureState: String
        /// Where Apple's detection saw a hand. One bit for every square of
        /// HandMask, row by row, on the page or the watched part of a surface.
        var people: Data?
        /// Where those squares are, relative to the board on a surface or the
        /// anchor on paper: the middle (3 numbers), the directions to the right
        /// and up (3 each), width and height.
        var area: [Float]?
        /// The pen's tip, its other end and half its width, from the middle of the area.
        var pen: [Float]?
        /// The mask setting, such as "both" or "off". In "ours" Apple's
        /// detection is off, and `people` is what our own mask found by colour.
        var masks: String?
        /// When the camera took the picture that `people` and `cover` belong to, in
        /// the same seconds as `time`. It's usually a picture or two older.
        var peopleTime: Double?
        /// The squares that our own mask hides, packed like `people`.
        var cover: Data?
    }

    /// Points of the room that are new, or were moved by more than a centimetre.
    struct Points: Codable {
        var time: Double
        /// Running numbers. A point keeps its number for the whole clip.
        var ids: [Int]
        /// x, y, z of each point in the room, in metres.
        var points: [Double]
    }

    /// A flat surface that ARKit found or changed.
    struct Plane: Codable {
        var time: Double
        var id: String
        /// Such as "table", "floor" or "wall".
        var type: String?
        /// 16 numbers, column by column.
        var transform: [Double]?
        /// Its outline as x, z in the plane's own directions.
        var boundary: [Double]?
        /// True when ARKit took it away. Then there's nothing else.
        var removed: Bool?
    }

    var version = 6
    var device: String
    var picture: String
    /// Seconds in the report at which the clip began.
    var startInReport: Double
    /// The text report from the end of the clip.
    var report = ""
    var pictures: [Picture] = []
    /// The room as it's discovered, looked at twice a second.
    var cloud: [Points]?
    var planes: [Plane]?

    static let roomInterval: TimeInterval = 0.5

    /// Whole millimetres keep the file small.
    static func rounded(_ values: [Float]) -> [Double] {
        values.map { (Double($0) * 1000).rounded() / 1000 }
    }

    /// Notes which points changed since they were last written down.
    struct PointNotes {
        private var written: [UInt64: (number: Int, place: Vector)] = [:]
        /// ARKit can see thousands of points in 30 seconds. The file stays small.
        static let mostAtOnce = 3000

        mutating func changes(in seen: [(id: UInt64, place: Vector)], at time: Double) -> Points? {
            var result = Points(time: time, ids: [], points: [])
            for (id, place) in seen {
                let old = written[id]
                if let old, length(old.place - place) <= 0.01 { continue }
                guard result.ids.count < Self.mostAtOnce else { break }
                let number = old?.number ?? written.count
                written[id] = (number, place)
                result.ids.append(number)
                result.points += TestClip.rounded([place.x, place.y, place.z])
            }
            return result.ids.isEmpty ? nil : result
        }
    }

    static func numbers(for page: Page) -> [Float] {
        [page.pose.center, page.pose.right, page.pose.up].flatMap { [$0.x, $0.y, $0.z] } + [page.width, page.height]
    }

    /// Eight squares in every byte, the first one in the highest bit.
    static func packed(_ squares: [Bool]) -> Data {
        var bytes = [UInt8](repeating: 0, count: (squares.count + 7) / 8)
        for i in squares.indices where squares[i] { bytes[i / 8] |= 128 >> UInt8(i % 8) }
        return Data(bytes)
    }

    static func unpacked(_ data: Data, count: Int) -> [Bool] {
        let bytes = [UInt8](data)
        return (0..<count).map { $0 / 8 < bytes.count && bytes[$0 / 8] & (128 >> UInt8($0 % 8)) != 0 }
    }

    /// Clips stop by themselves after this many seconds, so they stay easy to send.
    static let longest: TimeInterval = 30

    /// Marks our data in a video file.
    static let marker = "TraceOverlayClip"

    /// Puts the data at the end of the video file, so there is only one file to
    /// send. Video players skip parts that they don't know.
    /// `Tests/Clip/read-clip.py` takes it out again.
    func save(into video: URL) throws {
        let data = try JSONEncoder().encode(self)
        // A part of a video file starts with its length, a type, and here a marker.
        let length = UInt32(8 + 16 + data.count)
        var part = Data([24, 16, 8, 0].map { UInt8(length >> $0 & 255) })
        part += Data("uuid".utf8) + Data(Self.marker.utf8) + data

        let file = try FileHandle(forWritingTo: video)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: part)
    }
}
