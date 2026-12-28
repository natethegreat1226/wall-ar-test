import Foundation

/// A position in a camera picture, in pixels from the top left.
typealias Pixel = SIMD2<Float>

/// Where the camera was, and how it turns points in the room into pixels.
struct CameraView {
    var position: Vector
    /// The directions in the room that are right, down and forward in the picture.
    var right: Vector
    var down: Vector
    var forward: Vector
    /// The lens: how strongly it enlarges, and the pixel it points at.
    var focalLength: Pixel
    var opticalCenter: Pixel

    /// The pixel where a point in the room shows up. Nil if it's behind the camera.
    func pixel(of point: Vector) -> Pixel? {
        let toPoint = point - position
        let depth = dot(toPoint, forward)
        guard depth > 0.01 else { return nil }

        return Pixel(dot(toPoint, right), dot(toPoint, down)) / depth * focalLength + opticalCenter
    }

    /// The direction in the room that a pixel looks at.
    func direction(through pixel: Pixel) -> Vector {
        let slope = (pixel - opticalCenter) / focalLength
        return normalized(forward + right * slope.x + down * slope.y)
    }

    /// The same view of something that was moved from one place to another,
    /// together with the camera.
    func carried(from old: PicturePose, to new: PicturePose) -> CameraView {
        var result = self
        result.position = new.center + new.direction(position - old.center, from: old)
        // A view is moved along many times, so small errors may not add up.
        result.forward = normalized(new.direction(forward, from: old))
        let down = new.direction(down, from: old)
        result.down = normalized(down - result.forward * dot(down, result.forward))
        result.right = cross(result.down, result.forward)
        return result
    }

    /// How many pixels one metre covers at the distance of `point`.
    func pixelsPerMetre(at point: Vector) -> Float {
        focalLength.x / max(0.01, dot(point - position, forward))
    }
}

/// A grey camera picture. It only points at the pixels, so it must not be
/// used after the camera has taken them back.
struct GrayImage {
    var pixels: UnsafePointer<UInt8>
    var width: Int
    var height: Int
    var bytesPerRow: Int

    func brightness(at pixel: Pixel) -> Float? {
        guard pixel.x >= 0, pixel.y >= 0 else { return nil }

        let x = Int(pixel.x)
        let y = Int(pixel.y)
        guard x < width - 1, y < height - 1 else { return nil }

        // Mix the four pixels around the position.
        let row = pixels + y * bytesPerRow + x
        let nextRow = row + bytesPerRow
        let mixX = pixel.x - Float(x)
        let mixY = pixel.y - Float(y)
        let top = Float(row[0]) * (1 - mixX) + Float(row[1]) * mixX
        let bottom = Float(nextRow[0]) * (1 - mixX) + Float(nextRow[1]) * mixX
        return top * (1 - mixY) + bottom * mixY
    }
}
