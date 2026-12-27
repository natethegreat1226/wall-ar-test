import RealityKit

/// The flat picture in the 3D scene.
@MainActor
final class PictureEntity {
    let entity = ModelEntity()

    private var texture: TextureResource?
    private var textureName: ObjectIdentifier?

    func update(picture: TestPicture, width: Float, height: Float, opacity: Float) {
        // Loading a picture is slow, so it's only done when the picture changes.
        let name = ObjectIdentifier(picture.image)
        if textureName != name {
            texture = try? TextureResource.generate(from: picture.image, options: .init(semantic: .color))
            textureName = name
        }

        var material = UnlitMaterial()
        if let texture {
            material.color = .init(tint: .white, texture: .init(texture))
        }
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        entity.model = ModelComponent(
            mesh: .generatePlane(width: width, height: height),
            materials: [material]
        )
    }
}
