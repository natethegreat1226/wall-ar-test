import CoreGraphics
import Foundation
import RealityKit

/// The flat picture in the 3D scene, with a hole where a hand covers it.
@MainActor
final class PictureEntity {
    let entity = ModelEntity()

    private var texture: TextureResource?
    private var shownImage: CGImage?
    private static let openMask = MaskPicture.showingAll.texture
    private var maskTexture = PictureEntity.openMask
    private var shownMask: MaskPicture?
    /// How often the mask changed, for the report.
    private(set) var maskChanges = 0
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
    ///
    /// Every mask gets a new texture. Changing the contents of a texture that is
    /// being drawn, or taking a mask off a material, isn't reliable in RealityKit.
    func applyMask(_ mask: MaskPicture?) {
        guard mask != shownMask,
              let newTexture = mask == nil ? Self.openMask : mask?.texture
        else { return }
        shownMask = mask
        maskChanges += 1
        maskTexture = newTexture
        updateMaterial()
    }

    /// The share of the picture that the mask hides, from 0 to 1.
    var hiddenShare: Float {
        guard let pixels = shownMask?.pixels, !pixels.isEmpty else { return 0 }
        return 1 - Float(pixels.reduce(0) { $0 + Int($1) }) / Float(pixels.count * 255)
    }

    /// False when something is missing that the picture needs to be drawn.
    var isReady: Bool {
        entity.isActive && texture != nil && maskTexture != nil && size.x > 0 && size.y > 0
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
    static let showingAll = MaskPicture(
        isCovered: [Bool](repeating: false, count: HandMask.rows * HandMask.columns),
        pageWidth: 1, pageHeight: 1, layout: PictureLayout(), pictureSize: (1, 0.1)
    )

    @MainActor
    var texture: TextureResource? {
        image.flatMap {
            try? TextureResource.generate(from: $0, options: .init(semantic: .raw, mipmapsMode: .none))
        }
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
