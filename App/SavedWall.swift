import ARKit
import UIKit

/// A wall with its picture, saved to go on with later: ARKit's map of the room
/// and everything about the picture.
struct SavedWall: @unchecked Sendable {
    private struct Details: Codable {
        var anchorID: UUID
        var pictureName: String
        var layout: PictureLayout
        var filter: PictureFilter
        var opacity: Float
        var showsGrid: Bool?
        /// The board's place relative to its anchor, 16 numbers column by column.
        var board: [Float]
    }

    var map: ARWorldMap
    /// The anchor in the map that the picture hangs on.
    var anchorID: UUID
    var picture: TestPicture
    var layout: PictureLayout
    var filter: PictureFilter
    var opacity: Float
    var showsGrid: Bool
    var board: simd_float4x4

    private static var folder: URL {
        URL.documentsDirectory.appendingPathComponent("SavedWall", isDirectory: true)
    }
    private static var mapFile: URL { folder.appendingPathComponent("room.map") }
    private static var pictureFile: URL { folder.appendingPathComponent("picture.png") }
    private static var detailsFile: URL { folder.appendingPathComponent("details.json") }

    /// When the wall was saved. Nil if there is none.
    static var savedAt: Date? {
        try? FileManager.default.attributesOfItem(atPath: detailsFile.path)[.modificationDate] as? Date
    }

    static var exists: Bool {
        FileManager.default.fileExists(atPath: detailsFile.path)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)

        let mapData = try NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
        let columns = [board.columns.0, board.columns.1, board.columns.2, board.columns.3]
        let details = Details(
            anchorID: anchorID,
            pictureName: picture.name,
            layout: layout,
            filter: filter,
            opacity: opacity,
            showsGrid: showsGrid,
            board: columns.flatMap { [$0.x, $0.y, $0.z, $0.w] }
        )

        // The details come last: they only exist when the rest was saved.
        try mapData.write(to: Self.mapFile, options: .atomic)
        try UIImage(cgImage: picture.image).pngData()?.write(to: Self.pictureFile, options: .atomic)
        try JSONEncoder().encode(details).write(to: Self.detailsFile, options: .atomic)
    }

    static func open() throws -> SavedWall? {
        let details = try JSONDecoder().decode(Details.self, from: Data(contentsOf: detailsFile))
        let map = try NSKeyedUnarchiver.unarchivedObject(
            ofClass: ARWorldMap.self,
            from: Data(contentsOf: mapFile)
        )
        let image = UIImage(contentsOfFile: pictureFile.path)?.cgImage
        guard let map, let image, details.board.count == 16 else { return nil }

        let columns = (0..<4).map { column in
            SIMD4(
                details.board[column * 4], details.board[column * 4 + 1],
                details.board[column * 4 + 2], details.board[column * 4 + 3]
            )
        }
        return SavedWall(
            map: map,
            anchorID: details.anchorID,
            picture: TestPicture(name: details.pictureName, image: image),
            layout: details.layout,
            filter: details.filter,
            opacity: details.opacity,
            showsGrid: details.showsGrid ?? false,
            board: simd_float4x4(columns)
        )
    }
}
