import ARKit
import RealityKit

/// The part of the 3D scene that holds the picture:
///
///     ARKit anchor     a fixed place in the room, kept by ARKit
///     └ board          the wall spot or the sheet of paper
///       ├ picture      can be moved, turned and resized on the board
///       ├ green dot    from "Mark spot"
///       ├ outline      while the page is scanned
///       └ edge marks   developer view
///
/// On a wall the board stays where it is. On paper it follows the sheet.
@MainActor
final class SceneBoard {
    static let anchorName = "picture"

    let picture = PictureEntity()
    let edgeMarks = EdgeMarks()
    let outline = PageOutline()

    private(set) var anchor: ARAnchor?
    private let arView: ARView
    private let board = Entity()
    private var holder: AnchorEntity?
    private var spot: ModelEntity?

    init(arView: ARView) {
        self.arView = arView
        board.addChild(picture.entity)
        board.addChild(edgeMarks.entity)
        board.addChild(outline.entity)
    }

    var isPlaced: Bool { anchor != nil }

    /// Where the board is relative to the anchor.
    var transform: simd_float4x4 {
        get { board.transform.matrix }
        set { board.transform = Transform(matrix: newValue) }
    }

    func place(at pose: PicturePose) {
        remove()
        let newAnchor = ARAnchor(name: Self.anchorName, transform: simd_float4x4(pose))
        arView.session.add(anchor: newAnchor)
        attach(to: newAnchor, transform: matrix_identity_float4x4)
    }

    /// Hangs the board on an anchor that ARKit knows already.
    func attach(to newAnchor: ARAnchor, transform newTransform: simd_float4x4) {
        let newHolder = AnchorEntity(anchor: newAnchor)
        transform = newTransform
        newHolder.addChild(board)
        arView.scene.addAnchor(newHolder)
        anchor = newAnchor
        holder = newHolder
    }

    func remove() {
        if let anchor {
            arView.session.remove(anchor: anchor)
        }
        removeSpot()
        board.removeFromParent()
        holder?.removeFromParent()
        anchor = nil
        holder = nil
        picture.applyMask(nil)
    }

    func layOutPicture(_ layout: PictureLayout) {
        picture.entity.position = [layout.right, layout.up, 0]
        picture.entity.orientation = simd_quatf(angle: layout.rotation, axis: [0, 0, 1])
    }

    func showSpot(_ place: PicturePose.Spot, radius: Float) {
        removeSpot()
        let dot = ModelEntity(
            mesh: .generateSphere(radius: radius),
            materials: [UnlitMaterial(color: .green)]
        )
        dot.position = [place.right, place.up, 0]
        board.addChild(dot)
        spot = dot
    }

    private func removeSpot() {
        spot?.removeFromParent()
        spot = nil
    }

    /// Where ARKit thinks the anchor is now. It keeps improving its map of the
    /// room, so this can differ from where the anchor was placed.
    func anchorTransform(in frame: ARFrame) -> simd_float4x4? {
        guard let anchor else { return nil }
        return frame.anchors.first { $0.identifier == anchor.identifier }?.transform
    }

    func pose(in frame: ARFrame) -> PicturePose? {
        anchorTransform(in: frame).map { PicturePose($0 * transform) }
    }

    /// How far ARKit has moved the anchor since it was placed.
    func correction(in frame: ARFrame) -> Float? {
        guard let anchor, let now = anchorTransform(in: frame) else { return nil }
        return length(now.position - anchor.transform.position)
    }
}
