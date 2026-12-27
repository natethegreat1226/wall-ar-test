import CoreGraphics
import Foundation

/// Applies the chosen style to a picture in the background.
actor PicturePreparer {
    /// The filters were tuned for pictures of about this size.
    private static let longestSide = 1400

    func prepare(_ picture: TestPicture, with filter: PictureFilter) -> CGImage? {
        guard filter.style != .original || filter.removesBackground else { return picture.image }

        guard let source = Self.read(picture.image) else { return nil }
        return Self.makeImage(from: filter.apply(to: source))
    }

    /// Draws the picture at the right size and takes out its pixels.
    private static func read(_ image: CGImage) -> FilterImage? {
        let scale = Double(longestSide) / Double(max(image.width, image.height))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        let wasDrawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = makeContext(bytes.baseAddress, width: width, height: height) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard wasDrawn else { return nil }

        // Core Graphics multiplies colours by their opacity. The filters don't.
        for pixel in stride(from: 0, to: pixels.count, by: 4) where pixels[pixel + 3] < 255 {
            let alpha = Int(pixels[pixel + 3])
            for channel in pixel..<(pixel + 3) {
                pixels[channel] = alpha == 0 ? 0 : UInt8(min(255, Int(pixels[channel]) * 255 / alpha))
            }
        }
        return FilterImage(width: width, height: height, pixels: pixels)
    }

    private static func makeImage(from picture: FilterImage) -> CGImage? {
        var pixels = picture.pixels
        for pixel in stride(from: 0, to: pixels.count, by: 4) where pixels[pixel + 3] < 255 {
            let alpha = Int(pixels[pixel + 3])
            for channel in pixel..<(pixel + 3) {
                pixels[channel] = UInt8(Int(pixels[channel]) * alpha / 255)
            }
        }
        return pixels.withUnsafeMutableBytes { bytes in
            makeContext(bytes.baseAddress, width: picture.width, height: picture.height)?.makeImage()
        }
    }

    private static func makeContext(
        _ data: UnsafeMutableRawPointer?,
        width: Int,
        height: Int
    ) -> CGContext? {
        CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
