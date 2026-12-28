// A desk with a sheet of paper that only exists in the computer. Tests film it.

import Foundation

let imageWidth = 1920
let imageHeight = 1440

/// A phone looking at the middle of the desk.
func camera(angleAround: Float, height: Float, distance: Float) -> CameraView {
    let radians = Double(angleAround) * .pi / 180
    let position = Vector(distance * Float(sin(radians)), height, distance * Float(cos(radians)))
    let forward = normalized(-position)
    let right = normalized(cross(forward, Vector(0, 1, 0)))
    return CameraView(
        position: position, right: right, down: cross(forward, right), forward: forward,
        focalLength: Pixel(1450, 1450), opticalCenter: Pixel(960, 720)
    )
}

/// A page lying on the desk (height 0), turned by `turn` degrees.
func pageOnDesk(x: Float = 0, z: Float = 0, turn: Float = 0) -> Page {
    let radians = Double(turn) * .pi / 180
    let up = Vector(Float(sin(radians)), 0, -Float(cos(radians)))
    let normal = Vector(0, 1, 0)
    return Page(
        pose: PicturePose(center: Vector(x, 0, z), right: cross(up, normal), up: up, normal: normal),
        width: 0.216, height: 0.263
    )
}

/// A quick source of camera noise that is the same in every run.
struct Noise {
    private var state: UInt32 = 1

    mutating func next() -> Float {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Float((state >> 24) % 9) - 4
    }
}

var noise = Noise()

extension CameraView {
    /// The same camera in an upright phone. Its picture lies on its side.
    var onItsSide: CameraView {
        var result = self
        result.right = down
        result.down = -right
        return result
    }
}

/// Something with a straight edge, such as a sleeve, that covers everything on
/// the page's right side from `from` on. In metres from the page's middle.
struct SlidingEdge {
    var from: Float
}

enum Desk {
    case wood
    /// As bright as the paper. Only shadows show where the paper ends: a soft
    /// one at the left and below, and a faint thin line at the other sides.
    case white
    /// Light from the left: the desk is a bit brighter than the paper there,
    /// and only a little darker on the other side.
    case bright
}

extension Desk {
    /// How bright the desk is at a place outside the page.
    func brightness(at spot: PicturePose.Spot, around page: Page) -> Float {
        switch self {
        case .wood:
            return 85 + 12 * Float(sin(Double(spot.right * 160 + spot.up * 15)))
        case .bright:
            return spot.right < 0 ? 215 : 199
        case .white:
            let marble = 200 + 3 * Float(sin(Double(spot.right * 90 + spot.up * 40)))
            let left = -page.width / 2 - spot.right
            let below = -page.height / 2 - spot.up
            let other = max(spot.right - page.width / 2, spot.up - page.height / 2)
            if other > 0 { return marble - (other < 0.001 ? 14 : 0) }
            return marble - 40 * max(0, 1 - max(left, below) / 0.005)
        }
    }
}

/// Films the page. `hand` is a strip that covers the page from the lower right.
/// Squared paper with a few blocks of print near the upper side.
func printed(at spot: PicturePose.Spot, on page: Page) -> Float {
    func isNearLine(_ value: Float) -> Bool {
        abs(value / 0.005 - (value / 0.005).rounded()) * 0.005 < 0.0003
    }
    let below = page.height / 2 - spot.up
    if below > 0.015, below < 0.03, spot.right > -0.05, spot.right < 0.06 {
        return Int((spot.right + 1) / 0.011) % 3 == 0 || below > 0.026 ? 205 : 50
    }
    // The squares end before the paper does.
    guard abs(spot.right) < page.width / 2 - 0.007, below > 0.007, below < page.height - 0.007 else { return 205 }
    return isNearLine(spot.right) || isNearLine(spot.up) ? 170 : 205
}

func film(_ page: Page, _ camera: CameraView, handWidth: Float = 0, handBrightness: Float = 150, covering edge: SlidingEdge? = nil, isPrinted: Bool = false, on desk: Desk = .wood) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: imageWidth * imageHeight)
    for y in 0..<imageHeight {
        for x in 0..<imageWidth {
            let direction = camera.direction(through: Pixel(Float(x), Float(y)))
            var brightness: Float = 40
            if let spot = page.pose.spot(alongRayFrom: camera.position, direction: direction) {
                // The desk, and paper with a few drawn lines.
                brightness = desk.brightness(at: spot, around: page)
                if abs(spot.right) < page.width / 2, abs(spot.up) < page.height / 2 {
                    brightness = 205
                    let ringDistance = abs((spot.right * spot.right + spot.up * spot.up).squareRoot() - 0.06)
                    if ringDistance < 0.0008 { brightness = 60 }
                    if isPrinted { brightness = min(brightness, printed(at: spot, on: page)) }
                }
                // The arm runs from the lower right corner to the middle.
                let alongArm = (spot.right - spot.up) * 0.7071
                let acrossArm = (spot.right + spot.up) * 0.7071
                if handWidth > 0, alongArm > -0.02, abs(acrossArm) < handWidth / 2 { brightness = handBrightness }
                if let edge, spot.right > edge.from { brightness = 120 }
            }
            brightness += noise.next()
            pixels[y * imageWidth + x] = UInt8(max(0, min(255, brightness)))
        }
    }
    return pixels
}
