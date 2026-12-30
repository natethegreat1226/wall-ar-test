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
    private var shape: PictureShape?
    private var opacity: Float = 1

    /// - Parameter shape: the part to show. Nil shows all of it.
    func show(_ image: CGImage, size newSize: SIMD2<Float>, shape newShape: PictureShape? = nil, opacity newOpacity: Float) {
        // Loading a picture is slow, so it's only done when the picture changes.
        if image !== shownImage {
            texture = try? TextureResource.generate(from: image, options: .init(semantic: .color))
            shownImage = image
        }
        opacity = newOpacity
        let isSameShape = newShape.map { new in shape.map { $0.looksLike(new) } ?? false } ?? (shape == nil)
        if newSize != size || !isSameShape || entity.model == nil {
            size = newSize
            shape = newShape
            entity.model = ModelComponent(
                mesh: shape.flatMap { Self.mesh(of: $0, size: size) } ?? .generatePlane(width: size.x, height: size.y),
                materials: []
            )
        }
        updateMaterial()
    }

    /// Triangles that show their part of the picture.
    private static func mesh(of shape: PictureShape, size: SIMD2<Float>) -> MeshResource? {
        guard !shape.triangles.isEmpty, size.x > 0, size.y > 0 else { return nil }
        var description = MeshDescriptor(name: "part of the picture")
        description.positions = MeshBuffer(shape.corners.map { SIMD3<Float>($0.x, $0.y, 0) })
        description.normals = MeshBuffer(shape.corners.map { _ in SIMD3<Float>(0, 0, 1) })
        description.textureCoordinates = MeshBuffer(shape.spots.map { spot in
            let up = spot.y / size.y + 0.5
            return SIMD2<Float>(spot.x / size.x + 0.5, textureStartsBelow ? up : 1 - up)
        })
        description.primitives = .triangles(shape.triangles)
        return try? MeshResource.generate(from: [description])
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
