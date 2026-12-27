import CoreGraphics
import Foundation
import RealityKit

/// The flat picture in the 3D scene, with a hole where a hand covers it.
@MainActor
final class PictureEntity {
    let entity = ModelEntity()

    private var texture: TextureResource?
    private var shownImage: CGImage?
    private var maskTexture: TextureResource?
    private var maskSize = CGSize.zero
    private var shownMask: MaskPicture?
    private var size = SIMD2<Float>.zero
    private var opacity: Float = 1

    func show(_ image: CGImage, size newSize: SIMD2<Float>, opacity newOpacity: Float) {
        // Loading a picture is slow, so it's only done when the picture changes.
        if image !== shownImage {
            texture = try? TextureResource.generate(from: image, options: .init(semantic: .color))
            shownImage = image
        }
        opacity = newOpacity
        if newSize != size || entity.model == nil {
            size = newSize
            entity.model = ModelComponent(
                mesh: .generatePlane(width: size.x, height: size.y),
                materials: []
            )
        }
        updateMaterial()
    }

    /// Hides the parts of the picture that a hand is in front of. Nil shows it all.
    func applyMask(_ mask: MaskPicture?) {
        // RealityKit keeps using a mask after it's taken off the material. So
        // the last mask stays, with every part of the picture showing.
        let newMask = mask ?? shownMask?.showingEverything
        guard newMask != shownMask, let image = newMask?.image else { return }
        shownMask = newMask

        let newMaskSize = CGSize(width: image.width, height: image.height)
        let options = TextureResource.CreateOptions(semantic: .raw, mipmapsMode: .none)
        if let maskTexture, maskSize == newMaskSize {
            // The material keeps using the same texture, with new contents.
            try? maskTexture.replace(withImage: image, options: options)
        } else {
            maskTexture = try? TextureResource.generate(from: image, options: options)
            maskSize = newMaskSize
            updateMaterial()
        }
    }

    private func updateMaterial() {
        var material = UnlitMaterial()
        if let texture {
            material.color = .init(tint: .white, texture: .init(texture))
        }
        material.blending = .transparent(
            opacity: .init(scale: opacity, texture: maskTexture.map { .init($0) })
        )
        entity.model?.materials = [material]
    }
}

private extension MaskPicture {
    var showingEverything: MaskPicture {
        var result = self
        result.pixels = [UInt8](repeating: 255, count: pixels.count)
        return result
    }

    /// The same value in all four channels, so it doesn't matter which one is read.
    var image: CGImage? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(pixels.count * 4)
        for value in pixels {
            bytes += [value, value, value, value]
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: Self.width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: Self.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
