// Checks the picture filters on small made-up pictures, and how long they take.
// Run from the repository folder:
//   swiftc -O App/PictureFilter.swift Tests/Filters/main.swift -o /tmp/filters-test && /tmp/filters-test

import Foundation

var failures = 0

func check(_ passed: Bool, _ name: String) {
    print(passed ? "ok    \(name)" : "FAIL  \(name)")
    if !passed { failures += 1 }
}

typealias Color = SIMD4<UInt8>
let white = Color(255, 255, 255, 255)
let black = Color(0, 0, 0, 255)

func makePicture(_ width: Int, _ height: Int, color: (_ x: Int, _ y: Int) -> Color) -> FilterImage {
    var pixels: [UInt8] = []
    pixels.reserveCapacity(width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let color = color(x, y)
            pixels.append(color.x)
            pixels.append(color.y)
            pixels.append(color.z)
            pixels.append(color.w)
        }
    }
    return FilterImage(width: width, height: height, pixels: pixels)
}

func color(_ image: FilterImage, _ x: Int, _ y: Int) -> Color {
    let start = (y * image.width + x) * 4
    return Color(image.pixels[start], image.pixels[start + 1], image.pixels[start + 2], image.pixels[start + 3])
}

/// The share of the picture that has ink.
func inkShare(_ image: FilterImage) -> Float {
    let inked = stride(from: 3, to: image.pixels.count, by: 4).filter { image.pixels[$0] > 127 }
    return Float(inked.count) / Float(image.pixelCount)
}

// A picture with a line 9 pixels thick, from x 146 to 154, and a speck.
let lineDrawing = makePicture(300, 200) { x, y in
    let isLine = abs(x - 150) <= 4 && (20..<180).contains(y)
    let isSpeck = x == 40 && y == 40
    return isLine || isSpeck ? black : white
}

// Photo and gray.
let seeThroughRed = makePicture(4, 3) { _, _ in Color(255, 0, 0, 90) }
check(PictureFilter().apply(to: seeThroughRed) == seeThroughRed, "photo: nothing changes")
check(color(PictureFilter(style: .gray).apply(to: seeThroughRed), 2, 1) == Color(76, 76, 76, 90),
      "gray: red becomes dark gray and stays see-through")

// Drawing.
let ink = SIMD3<UInt8>(10, 92, 255)
let traced = PictureFilter(style: .drawing, inkColor: ink).apply(to: lineDrawing)
check(color(traced, 150, 100) == Color(10, 92, 255, color(traced, 150, 100).w), "drawing: lines have the ink colour")
check(color(traced, 150, 100).w > 100, "drawing: the line is there, in its middle")
check(color(traced, 146, 100).w == 0, "drawing: a thick line becomes thin")
check(color(traced, 80, 100).w == 0, "drawing: paper is see-through")
check(color(traced, 40, 40).w == 0, "drawing: a speck is dropped")

let inkShares = (1...8).map { inkShare(PictureFilter(style: .drawing, thickness: $0).apply(to: lineDrawing)) }
check(inkShares[7] > inkShares[5] && inkShares[5] > inkShares[4] && inkShares[4] >= inkShares[0],
      "drawing: a higher thickness gives bolder lines")

// A drawing photographed with a shadow over one side.
let shadedDrawing = makePicture(300, 200) { x, y in
    let paper = 250 - x / 2
    let gray = UInt8(abs(x - 150) <= 2 && (20..<180).contains(y) ? paper / 3 : paper)
    return Color(gray, gray, gray, 255)
}
let shadedTraced = PictureFilter(style: .drawing).apply(to: shadedDrawing)
check(color(shadedTraced, 150, 100).w > 100 && color(shadedTraced, 280, 100).w == 0,
      "drawing: uneven light gives no ink")

// Lines of a photo: a dark circle in front of something light.
let circle = makePicture(1000, 1000) { x, y in
    let isInside = (x - 500) * (x - 500) + (y - 500) * (y - 500) < 300 * 300
    return isInside ? Color(90, 60, 40, 255) : Color(210, 220, 230, 255)
}
let outlined = PictureFilter(style: .outline).apply(to: circle)
let inkNearRim = (285...300).map { color(outlined, 500 + $0, 500).w }.max() ?? 0
check(inkNearRim > 100, "lines: the circle has an outline")
check(color(outlined, 500, 500).w == 0 && color(outlined, 20, 20).w == 0, "lines: flat areas stay empty")
check(inkShare(outlined) < 0.05, "lines: only the outline is drawn")

// Tones.
let slope = makePicture(300, 100) { x, _ in
    let gray = UInt8(x * 255 / 299)
    return Color(gray, gray, gray, 255)
}
for count in [1, 2, 4, 6] {
    let toned = PictureFilter(style: .tones, toneCount: count).apply(to: slope)
    let found = Set(stride(from: 0, to: toned.pixels.count, by: 4).map { toned.pixels[$0] })
    check(found.count == count, "tones: \(count) wanted, \(found.count) found")
}
let fourTones = PictureFilter(style: .tones).apply(to: slope)
check(color(fourTones, 0, 50).x == 20 && color(fourTones, 299, 50).x == 235, "tones: from dark to light")

// Background.
let withoutBackground = PictureFilter(removesBackground: true).apply(to: circle)
check(color(withoutBackground, 5, 5).w == 0, "background: it is gone")
check(color(withoutBackground, 500, 500) == Color(90, 60, 40, 255), "background: the subject stays")
let tonesOfSubject = PictureFilter(style: .tones, removesBackground: true).apply(to: circle)
check(color(tonesOfSubject, 5, 5).w == 0 && color(tonesOfSubject, 500, 500).w == 255,
      "background: it stays away in other styles")

// Odd pictures and settings must not crash.
let everyStyle = PictureFilter.Style.allCases
for (width, height) in [(1, 1), (1, 40), (40, 1), (3, 2)] {
    let tiny = makePicture(width, height) { x, y in (x + y) % 2 == 0 ? black : white }
    let sizesMatch = everyStyle.allSatisfy { style in
        [1, 8].allSatisfy { thickness in
            let filter = PictureFilter(style: style, thickness: thickness, removesBackground: true)
            let result = filter.apply(to: tiny)
            return result.isUsable && result.width == width && result.height == height
        }
    }
    check(sizesMatch, "odd: a picture of \(width) by \(height) works")
}
let empty = FilterImage(width: 0, height: 0, pixels: [])
let broken = FilterImage(width: 9, height: 9, pixels: [1, 2, 3])
let invisible = makePicture(30, 30) { _, _ in Color(0, 0, 0, 0) }
check(everyStyle.allSatisfy { style in
    let filter = PictureFilter(style: style, detail: 900, thickness: -4, toneCount: 0, removesBackground: true)
    return filter.apply(to: empty) == empty && filter.apply(to: broken) == broken
        && filter.apply(to: invisible).isUsable
}, "odd: empty, broken and invisible pictures and wrong settings work")

let saved = PictureFilter(style: .outline, detail: 70, inkColor: ink, removesBackground: true)
let restored = try? JSONDecoder().decode(PictureFilter.self, from: JSONEncoder().encode(saved))
check(restored == saved, "settings: can be saved and read back")

// Speed, with a picture full of shapes and grain.
let large = makePicture(1500, 2000) { x, y in
    let shape = (x / 90 + y / 70) % 3 * 80
    let grain = (x &* 7919 ^ y &* 104_729) % 23
    return Color(UInt8(shape + grain), UInt8(shape + 20), UInt8(200 - shape), 255)
}
func seconds(_ filter: PictureFilter) -> Double {
    let start = Date()
    _ = filter.apply(to: large)
    return Date().timeIntervalSince(start)
}
for style in everyStyle {
    let time = seconds(PictureFilter(style: style))
    check(time < 2, "speed: \(style.rawValue) takes \(String(format: "%.2f", time)) s for 1500 by 2000")
}
let backgroundTime = seconds(PictureFilter(removesBackground: true))
check(backgroundTime < 2, "speed: background takes \(String(format: "%.2f", backgroundTime)) s")
let slowest = seconds(PictureFilter(style: .outline, thickness: 8, removesBackground: true))
check(slowest < 2, "speed: bold lines without background take \(String(format: "%.2f", slowest)) s")

exit(failures == 0 ? 0 : 1)
