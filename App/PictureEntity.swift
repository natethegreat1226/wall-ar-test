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
    private var part: [SIMD2<Float>]?
    private var opacity: Float = 1

    /// - Parameter part: the corners of the part to show, measured from the
    ///   picture's middle, counter-clockwise. Nil shows all of it.
    func show(_ image: CGImage, size newSize: SIMD2<Float>, part newPart: [SIMD2<Float>]? = nil, opacity newOpacity: Float) {
        // Loading a picture is slow, so it's only done when the picture changes.
        if image !== shownImage {
            texture = try? TextureResource.generate(from: image, options: .init(semantic: .color))
            shownImage = image
        }
        opacity = newOpacity
        if newSize != size || newPart != part || entity.model == nil {
            size = newSize
            part = newPart
            entity.model = ModelComponent(
                mesh: part.flatMap { Self.mesh(of: $0, size: size) } ?? .generatePlane(width: size.x, height: size.y),
                materials: []
            )
        }
        updateMaterial()
    }

    /// A flat shape that shows its part of the picture.
    private static func mesh(of corners: [SIMD2<Float>], size: SIMD2<Float>) -> MeshResource? {
        guard corners.count >= 3, size.x > 0, size.y > 0 else { return nil }
        var shape = MeshDescriptor(name: "part of the picture")
        shape.positions = MeshBuffer(corners.map { SIMD3<Float>($0.x, $0.y, 0) })
        shape.normals = MeshBuffer(corners.map { _ in SIMD3<Float>(0, 0, 1) })
        shape.textureCoordinates = MeshBuffer(corners.map { corner in
            let up = corner.y / size.y + 0.5
            return SIMD2<Float>(corner.x / size.x + 0.5, textureStartsBelow ? up : 1 - up)
        })
        // The shape has no dents, so triangles from its first corner fill it.
        shape.primitives = .triangles((1..<(corners.count - 1)).flatMap { [0, UInt32($0), UInt32($0 + 1)] })
        return try? MeshResource.generate(from: [shape])
    }

    /// Whether a texture's rows are counted from below. RealityKit's own plane
    /// tells, so that a cut picture can't end up upside down.
    private static let textureStartsBelow: Bool = {
        for model in MeshResource.generatePlane(width: 1, height: 1).contents.models {
            for part in model.parts {
                let places = part.positions.elements
                guard let textures = part.textureCoordinates?.elements,
                      let top = places.indices.max(by: { places[$0].y < places[$1].y }), top < textures.count
                else { continue }
                return textures[top].y > 0.5
            }
        }
        return true
    }()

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
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
