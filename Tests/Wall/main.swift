// A nearly bare wall with two light switches, a dark table that stands in front
// of it, and a hand. ARKit slips, and WallTracker must bring the picture back.
// Run from the repository folder with Tests/run-linux.sh.
//
// With a grey picture of a real wall as raw bytes, it uses that instead:
//   wall <file> <width> <height> <millimetres per pixel>

import Foundation

var failures = 0

func check(_ passed: Bool, _ name: String) {
    print(passed ? "ok    \(name)" : "FAIL  \(name)")
    if !passed { failures += 1 }
}

/// The wall is at depth 0 and the phone looks at it from the front.
func phone(angleAround: Float, distance: Float, aim: Vector = .zero) -> CameraView {
    let radians = Double(angleAround) * .pi / 180
    let position = Vector(Float(sin(radians)), 0.15, Float(cos(radians))) * distance
    let forward = normalized(aim - position)
    let right = normalized(cross(forward, Vector(0, 1, 0)))
    return CameraView(
        position: position, right: right, down: cross(forward, right), forward: forward,
        focalLength: Pixel(1450, 1450), opticalCenter: Pixel(960, 720)
    ).onItsSide
}

struct Photo {
    var pixels: Data
    var width: Int
    var height: Int
    var pixelSize: Float
}

var photo: Photo?
if CommandLine.arguments.count > 4 {
    let arguments = CommandLine.arguments
    photo = Photo(
        pixels: try Data(contentsOf: URL(fileURLWithPath: arguments[1])),
        width: Int(arguments[2])!, height: Int(arguments[3])!, pixelSize: Float(arguments[4])! / 1000
    )
}

func wallBrightness(_ x: Float, _ y: Float) -> Float {
    if let photo {
        let column = Int(Float(photo.width) / 2 + x / photo.pixelSize)
        let row = Int(Float(photo.height) / 2 - y / photo.pixelSize)
        guard column >= 0, row >= 0, column < photo.width, row < photo.height else { return 180 }
        return Float(photo.pixels[row * photo.width + column])
    }
    let bare = 185 + 10 * y
    for middle in [Float(0.06), -0.09] {
        let (across, along) = (abs(x), abs(y - middle))
        if across < 0.058, along < 0.057 {
            if across > 0.056 || along > 0.055 { return bare - 30 }
            for switchMiddle in [Float(-0.024), 0.024] {
                let (a, b) = (abs(x - switchMiddle), along)
                if a < 0.017, b < 0.034 { return a > 0.0155 || b > 0.0325 ? bare - 35 : bare + 8 }
            }
            return bare + 14
        }
    }
    return bare
}

func film(_ camera: CameraView, hand: SIMD2<Float>?) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: imageWidth * imageHeight)
    for row in 0..<imageHeight {
        for column in 0..<imageWidth {
            let direction = camera.direction(through: Pixel(Float(column), Float(row)))
            func place(atDepth depth: Float) -> Vector {
                camera.position + direction * ((depth - camera.position.z) / direction.z)
            }
            let onWall = place(atDepth: 0)
            var brightness = wallBrightness(onWall.x, onWall.y)

            // The table stands 10 cm in front of the wall and has a pattern.
            let onTable = place(atDepth: 0.10)
            if photo == nil, onTable.y < -0.17 {
                // Stains of all sizes.
                let (a, b) = (Double(onTable.x), Double(onTable.y))
                brightness = 45 + 12 * Float(sin(a * 71 + b * 23) + sin(b * 97 - a * 31) * cos(a * 143))
            }
            if let hand {
                let onHand = place(atDepth: 0.03)
                let isArm = onHand.x > hand.x && abs(onHand.y - hand.y) < 0.035
                if isArm { brightness = 130 + 15 * Float(sin(Double(onHand.x * 300 + onHand.y * 200))) }
            }
            brightness += noise.next() / 2
            pixels[row * imageWidth + column] = UInt8(max(0, min(255, brightness)))
        }
    }
    return pixels
}

var tracker = WallTracker()
/// How far ARKit is wrong, and how far the board was moved to make up for it.
var slip = Vector.zero
var board = PicturePose(center: .zero, right: Vector(1, 0, 0), up: Vector(0, 1, 0), normal: Vector(0, 0, 1))
var times: [Double] = []

/// Takes one look and returns how far the picture is from its place on the wall.
func look(angle: Float, distance: Float = 0.72, hand: SIMD2<Float>? = nil) -> Float {
    let real = phone(angleAround: angle, distance: distance)
    let pixels = film(real, hand: hand)
    // What the app is told: the camera relative to the board.
    var told = real
    told.position += slip - board.center + Vector(noise.next(), noise.next(), noise.next()) * 0.0001
    func turned(_ v: Vector) -> Vector { Vector(dot(v, board.right), dot(v, board.up), v.z) }
    told.position = turned(told.position)
    (told.right, told.down, told.forward) = (turned(told.right), turned(told.down), turned(told.forward))

    let before = Date()
    let shift = pixels.withUnsafeBufferPointer {
        tracker.look(
            image: GrayImage(pixels: $0.baseAddress!, width: imageWidth, height: imageHeight, bytesPerRow: imageWidth),
            camera: told
        )
    }
    if ProcessInfo.processInfo.environment["SHOW"] != nil {
        print("     ", angle, "agree", tracker.matchCount, "proven", tracker.provenCount, "asked", tracker.lastShift * 1000,
              "moved", shift.map { $0.size * 1000 } ?? 0, "board", (board.center - slip) * 1000)
    }
    times.append(Date().timeIntervalSince(before) * 1000)
    if let shift { board = shift.applied(to: board) }

    // The worst corner of a picture of 17 by 23 cm.
    return [Vector(-0.085, 0.115, 0), Vector(0.085, 0.115, 0), Vector(0.085, -0.115, 0), Vector(-0.085, -0.115, 0)]
        .map { corner in length(board.center + board.right * corner.x + board.up * corner.y - corner - slip) }
        .max()! * 1000
}

var worst: Float = 0
for i in 0..<45 { worst = max(worst, look(angle: -22 + Float(i))) }
print("      \(tracker.provenCount) patches proven")
check(tracker.provenCount >= 3, "wall: finds details that lie on the wall")
check(worst < 1.5, "wall: walking past moves the picture by at most \(worst) mm")

worst = 0
for i in 0..<20 { worst = max(worst, look(angle: 20, hand: SIMD2(0.12 - 0.010 * Float(i), 0.06 - 0.004 * Float(i)))) }
check(worst < 1.5, "hand: moves the picture by at most \(worst) mm")

for (name, move) in [("small", Vector(0.004, -0.003, 0)), ("large", Vector(-0.030, 0.018, 0))] {
    slip += move
    var error: Float = 0
    for i in 0..<26 { error = look(angle: 18 + 0.1 * Float(i), hand: SIMD2(0.03, 0.07)) }
    check(error < 1.5, "slip: a \(name) one leaves \(error) mm, with the hand still there")
}

worst = 0
for i in 0..<30 { worst = max(worst, look(angle: 18 - 1.5 * Float(i), distance: 0.72 + 0.012 * Float(i))) }
check(worst < 2.5, "table: something in front of the wall moves the picture by at most \(worst) mm")

// A bare wall: nothing to hold on to, so nothing may happen.
if photo == nil {
    tracker = WallTracker()
    let far = Vector(0, 3, 0)
    var moved = false
    for i in 0..<20 {
        var camera = phone(angleAround: Float(i), distance: 0.5)
        camera.position += far
        let pixels = film(camera, hand: SIMD2(0.1 - 0.01 * Float(i), 3))
        camera.position -= far
        pixels.withUnsafeBufferPointer {
            let image = GrayImage(pixels: $0.baseAddress!, width: imageWidth, height: imageHeight, bytesPerRow: imageWidth)
            if tracker.look(image: image, camera: camera) != nil { moved = true }
        }
    }
    check(!moved, "bare wall: the picture is left alone")
}
times.sort()
print(String(format: "      typical look %.1f ms, slowest %.1f ms", times[times.count / 2], times.last!))

exit(failures == 0 ? 0 : 1)
