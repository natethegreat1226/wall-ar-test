import Foundation

/// A hand on the page, with a pen or with the fingers.
/// A corner that is folded over, or that rises and so looks moved outwards.
struct Corner {
    /// 1 or -1: which corner.
    var side: SIMD2<Float>
    /// Along both edges, in metres.
    var folded: Float = 0
    var lifted: Float = 0
}

struct Hand {
    var tip: SIMD2<Float>
    var isPen: Bool
}

/// A table with a sheet of paper, and the light on it.
struct Room {
    enum Print: String, CaseIterable { case blank, squared, lined, letterhead, drawing }
    enum Table: String, CaseIterable { case dark, wood, pale, tiles }

    static let width = 1920
    static let height = 1440

    let page: Page
    /// What somebody does to a corner while drawing.
    var bentCorner: Corner?
    /// How bright the tape on each corner is, from the upper right one on, and
    /// how far it reaches from the corner. Empty without tape.
    var tape: [(brightness: Float, reach: Float)] = []
    /// More sheets of the same paper that lie around.
    private(set) var otherPages: [Page] = []
    let paperName: String
    let print: Print
    let table: Table
    private(set) var paperBrightness: Float
    private(set) var tableBrightness: Float
    /// Light from one side: the share by which it changes over a metre.
    let slope: SIMD2<Float>
    private(set) var noise: Float
    private(set) var blur: Float
    let shadow: SIMD2<Float>
    let shadowDepth: Float
    let shadowSoftness: Float
    private(set) var skin: Float
    private var pixels = [UInt8](repeating: 0, count: Room.width * Room.height)
    private let noiseTable: [Float]

    var name: String {
        String(format: "%@ %@ %.0f on %@ %.0f, noise %.0f, shadow %.2f", paperName, print.rawValue, paperBrightness, table.rawValue, tableBrightness, noise, shadowDepth)
    }

    init(dice: inout Dice) {
        let papers: [(String, Float, Float)] = [("Letter", 0.2159, 0.2794), ("A4", 0.21, 0.297), ("A5", 0.148, 0.21), ("notebook", 0.17, 0.235)]
        let paper = papers.randomElement(using: &dice)!
        paperName = paper.0
        print = Print.allCases.randomElement(using: &dice)!
        table = Table.allCases.randomElement(using: &dice)!
        paperBrightness = dice.between(165, 225)
        switch table {
        case .dark: tableBrightness = dice.between(25, 60)
        case .wood: tableBrightness = dice.between(70, 125)
        case .pale: tableBrightness = paperBrightness - dice.between(12, 45)
        case .tiles: tableBrightness = dice.between(60, 130)
        }
        slope = SIMD2(dice.between(-0.5, 0.5), dice.between(-0.5, 0.5))
        noise = dice.between(1.5, 6)
        blur = dice.between(0.0003, 0.0009)
        shadow = SIMD2(dice.between(-0.03, 0.03), dice.between(-0.03, 0.03))
        shadowDepth = dice.between(0.05, 0.45)
        shadowSoftness = dice.between(0.004, 0.03)
        skin = dice.between(0.35, 0.8)
        let turn = Double(dice.between(-0.4, 0.4))
        let up = Vector(Float(sin(turn)), 0, -Float(cos(turn)))
        let normal = Vector(0, 1, 0)
        page = Page(
            pose: PicturePose(
                center: Vector(dice.between(-0.02, 0.02), 0, dice.between(-0.02, 0.02)),
                right: cross(up, normal), up: up, normal: normal
            ),
            width: paper.1, height: paper.2
        )
        noiseTable = (0..<65_536).map { _ in (dice.between(-1, 1) + dice.between(-1, 1)) }
    }

    /// Dim light: less contrast, and pictures that are blurred and smoothed. The
    /// numbers are close to a real clip from a dark kitchen.
    mutating func makeDim(dice: inout Dice) {
        let light = dice.between(0.35, 0.8)
        paperBrightness *= light
        tableBrightness *= light
        skin *= light
        noise = dice.between(0.5, 2.5)
        blur = dice.between(0.0006, 0.002)
        for _ in 0..<Int(dice.between(0, 4)) {
            let direction = Double(dice.between(0, 2 * .pi))
            var other = page
            other.pose = Shift(
                right: Float(cos(direction)) * dice.between(0.3, 0.45), up: Float(sin(direction)) * dice.between(0.36, 0.5),
                turn: dice.between(-0.3, 0.3)
            ).applied(to: page.pose)
            otherPages.append(other)
        }
    }

    func withImage<T>(_ action: (GrayImage) -> T) -> T {
        pixels.withUnsafeBufferPointer {
            action(GrayImage(pixels: $0.baseAddress!, width: Room.width, height: Room.height, bytesPerRow: Room.width))
        }
    }

    /// 1 inside, 0 outside, and soft in between. `distance` is positive inside.
    @inline(__always)
    private func soft(_ distance: Float, _ width: Float) -> Float {
        min(1, max(0, distance / width + 0.5))
    }

    @inline(__always)
    private func line(_ value: Float, every step: Float, thickness: Float) -> Float {
        let distance = abs(value / step - (value / step).rounded()) * step
        return soft(thickness / 2 - distance, blur)
    }

    /// How much ink is at a place on the page, from 0 to 1.
    @inline(__always)
    private func ink(_ x: Float, _ y: Float) -> Float {
        let edge = min(page.width / 2 - abs(x), page.height / 2 - abs(y))
        switch print {
        case .blank:
            return 0
        case .squared:
            return edge > 0.004 ? 0.25 * max(line(x, every: 0.005, thickness: 0.0003), line(y, every: 0.005, thickness: 0.0003)) : 0
        case .lined:
            return max(0.3 * line(y, every: 0.008, thickness: 0.0003), 0.35 * soft(0.0002 - abs(x + page.width * 0.35), blur))
        case .letterhead:
            // A frame near the edge, and rows of words.
            let frame = 0.6 * soft(0.0004 - abs(edge - 0.008), blur)
            let below = page.height / 2 - y
            if below > 0.02, below < 0.05, abs(x) < page.width * 0.3 {
                let row = Int(below / 0.006), word = Int((x + 1) / 0.0035)
                return (row * 31 + word * 17 + (row * word) % 7) % 5 < 2 && below.truncatingRemainder(dividingBy: 0.006) > 0.002 ? 0.75 : frame
            }
            return frame
        case .drawing:
            let circle = abs((x * x + y * y).squareRoot() - page.width * 0.3)
            let other = abs(((x - 0.02) * (x - 0.02) * 2 + (y + 0.03) * (y + 0.03)).squareRoot() - page.width * 0.18)
            let stroke = abs(y - 0.4 * x - 0.03)
            return 0.6 * soft(0.0004 - min(circle, other, abs(x) < 0.06 ? stroke : 1), blur)
        }
    }

    @inline(__always)
    private func surface(_ x: Float, _ y: Float) -> Float {
        switch table {
        case .dark, .wood:
            let grain = x * 130 + y * 14 + 3 * (y * 9 - (y * 9).rounded(.down))
            let wave = abs(grain - (grain / 2).rounded() * 2)
            return tableBrightness * (0.9 + 0.2 * wave)
        case .pale:
            return tableBrightness
        case .tiles:
            let isOdd = (Int((x + 5) / 0.045) + Int((y + 5) / 0.045)) % 2 == 0
            return tableBrightness * (isOdd ? 1.35 : 0.85)
        }
    }

    /// The distance to the hand: a fist, an arm, and a pen or a finger.
    /// Negative inside.
    @inline(__always)
    private func handDistance(_ x: Float, _ y: Float, _ hand: Hand) -> Float {
        let p = SIMD2(x, y) - hand.tip
        func capsule(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ radius: Float) -> Float {
            let ab = b - a
            let t = min(1, max(0, ((p - a) * ab).sum() / (ab * ab).sum()))
            let d = p - a - ab * t
            return (d * d).sum().squareRoot() - radius
        }
        let fist = SIMD2<Float>(0.045, -0.045)
        return min(
            capsule(.zero, fist, hand.isPen ? 0.004 : 0.009),
            capsule(fist, fist + SIMD2(0.02, -0.015), 0.036),
            capsule(fist + SIMD2(0.03, -0.03), fist + SIMD2(0.3, -0.36), 0.032)
        )
    }

    /// Takes a picture. Returns the share of the page that the hand covers.
    /// `motion` is how far the page moves while the picture is taken, in metres.
    @discardableResult
    mutating func film(_ camera: CameraView, page: Page, hand: Hand?, motion: Float = 0, dice: inout Dice) -> Float {
        // Rays change evenly from pixel to pixel, so the place on the table does
        // too, except for one division.
        let pose = page.pose
        let origin = camera.position - pose.center
        let above = dot(origin, pose.normal)
        let (startRight, startUp) = (dot(origin, pose.right), dot(origin, pose.up))
        let corner = camera.direction(through: Pixel(0, 0))
        let z = dot(corner, camera.forward)
        let first = corner / z
        let stepX = camera.right / camera.focalLength.x
        let stepY = camera.down / camera.focalLength.y
        let (halfWidth, halfHeight) = (page.width / 2, page.height / 2)
        let offset = Int(dice.next() % 65_536)
        // Light belongs to the room, so it doesn't move with the page.
        let home = self.page.pose
        let homeShift = pose.center - home.center
        let (homeRight, homeUp) = (dot(homeShift, home.right), dot(homeShift, home.up))
        var covered = 0, onPage = 0
        let turn = SIMD2(dot(pose.right, home.right), dot(pose.right, home.up))
        let others = otherPages.map { other -> (place: SIMD2<Float>, right: SIMD2<Float>, up: SIMD2<Float>) in
            func inRoom(_ v: Vector) -> SIMD2<Float> { SIMD2(dot(v, home.right), dot(v, home.up)) }
            return (inRoom(other.pose.center - home.center), inRoom(other.pose.right), inRoom(other.pose.up))
        }

        // A thin line that moves becomes wide and pale.
        let sharpness = blur / (blur + motion)
        let bent = bentCorner
        let tape = tape

        var result = pixels
        result.withUnsafeMutableBufferPointer { out in
            for row in 0..<Room.height {
                let base = first + stepY * Float(row)
                let (n0, r0, u0) = (dot(base, pose.normal), dot(base, pose.right), dot(base, pose.up))
                let (n1, r1, u1) = (dot(stepX, pose.normal), dot(stepX, pose.right), dot(stepX, pose.up))
                var noisePlace = (offset &+ row &* 40_503) & 65_535
                for column in 0..<Room.width {
                    let c = Float(column)
                    let down = n0 + n1 * c
                    noisePlace = (noisePlace &+ 1) & 65_535
                    guard down < -0.05 else { out[row * Room.width + column] = 60; continue }
                    let t = -above / down
                    let x = startRight + (r0 + r1 * c) * t
                    let y = startUp + (u0 + u1 * c) * t
                    // The same place in the room, for the table and the light.
                    let roomX = homeRight + x * turn.x - y * turn.y
                    let roomY = homeUp + x * turn.y + y * turn.x

                    var inside = min(halfWidth - abs(x), halfHeight - abs(y))
                    var isBack = false
                    if let corner = bent {
                        let a = halfWidth - corner.side.x * x, b = halfHeight - corner.side.y * y
                        if corner.lifted != 0 {
                            func rise(_ distance: Float) -> Float { let r = max(0, 1 - distance / 0.09); return corner.lifted * r * r }
                            inside = min(a + rise(b), b + rise(a), halfWidth + corner.side.x * x, halfHeight + corner.side.y * y)
                        }
                        if corner.folded > 0 {
                            inside = min(inside, (a + b - corner.folded) * 0.7071)
                            isBack = a < corner.folded && b < corner.folded
                        }
                    }
                    let paper = soft(inside, blur + motion)
                    var value: Float = 0
                    if paper > 0 { value += paper * paperBrightness * (isBack ? 0.93 : 1 - ink(x, y) * sharpness) }
                    if paper < 1 {
                        // The paper throws a thin shadow.
                        let contact = 1 - 0.12 * soft(0.0012 + inside, 0.001)
                        var below = surface(roomX, roomY)
                        for other in others {
                            let p = SIMD2(roomX, roomY) - other.place
                            let (x, y) = ((p * other.right).sum(), (p * other.up).sum())
                            let share = soft(min(halfWidth - abs(x), halfHeight - abs(y)), blur)
                            if share > 0 { below += share * (paperBrightness * 0.97 * (1 - ink(x, y)) - below) }
                        }
                        value += (1 - paper) * below * contact
                    }
                    if !tape.isEmpty {
                        // Square pieces that lie across the corners.
                        let piece = tape[(x > 0 ? 0 : 1) + (y > 0 ? 0 : 2)]
                        let distance = abs(abs(x) - halfWidth) + abs(abs(y) - halfHeight)
                        value += soft((piece.reach - distance) * 0.7071, blur + motion) * (piece.brightness - value)
                    }
                    // The hand, the arm and their shadow are all below and right of the tip.
                    if let hand, x - hand.tip.x > -0.06, y - hand.tip.y < 0.06 {
                        let dark = handDistance(x - shadow.x, y - shadow.y, hand)
                        value *= 1 - shadowDepth * soft(-dark, shadowSoftness)
                        let distance = handDistance(x, y, hand)
                        let share = soft(-distance, blur)
                        value += share * (255 * skin - value)
                        if inside > 0, share > 0.5 { covered += 1 }
                    }
                    if inside > 0 { onPage += 1 }
                    value *= 1 + slope.x * roomX + slope.y * roomY
                    value += noise * noiseTable[noisePlace]
                    out[row * Room.width + column] = UInt8(max(0, min(255, value)))
                }
            }
        }
        pixels = result
        return onPage > 0 ? Float(covered) / Float(onPage) : 0
    }

    /// The last picture, for a look at what was filmed.
    func save(to path: String) {
        var data = Data("P5 \(Room.width) \(Room.height) 255\n".utf8)
        data.append(contentsOf: pixels)
        try? data.write(to: URL(fileURLWithPath: path))
    }
}
