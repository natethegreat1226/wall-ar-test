import UIKit

/// The picture to put on the wall, ready for the AR view.
struct TestPicture {
    var name: String
    var image: CGImage

    /// True for the built-in grid, which stands in until a photo is chosen.
    var isTestGrid: Bool { name == Self.grid.name }

    /// Height divided by width.
    var shape: Float {
        Float(image.height) / Float(image.width)
    }
}

extension TestPicture {
    /// A 6 by 8 grid. At 60 cm wide every square is exactly 10 cm, so a ruler
    /// on the wall shows whether the size is right.
    static let grid: TestPicture = {
        let square: CGFloat = 200
        let size = CGSize(width: square * 6, height: square * 8)

        let image = draw(size: size) { context in
            UIColor.white.withAlphaComponent(0.25).setFill()
            context.fill(CGRect(origin: .zero, size: size))

            UIColor.systemRed.setStroke()
            for column in 0...6 {
                let x = CGFloat(column) * square
                strokeLine(from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: size.height), width: 8)
            }
            for row in 0...8 {
                let y = CGFloat(row) * square
                strokeLine(from: CGPoint(x: 0, y: y), to: CGPoint(x: size.width, y: y), width: 8)
            }

            // Diagonals make a tilt or a stretch easy to see.
            UIColor.systemBlue.setStroke()
            strokeLine(from: .zero, to: CGPoint(x: size.width, y: size.height), width: 5)
            strokeLine(from: CGPoint(x: size.width, y: 0), to: CGPoint(x: 0, y: size.height), width: 5)
        }
        return TestPicture(name: "test grid", image: image)
    }()

    /// Reads a photo from its file data. Returns nil if it isn't an image.
    static func photo(from data: Data) -> TestPicture? {
        guard let original = UIImage(data: data), original.size.width > 0 else { return nil }

        // Drawing it again turns it the right way up and limits its size.
        let longestSide: CGFloat = 2048
        let scale = min(1, longestSide / max(original.size.width, original.size.height))
        let size = CGSize(
            width: (original.size.width * scale).rounded(),
            height: (original.size.height * scale).rounded()
        )
        let image = draw(size: size) { _ in
            original.draw(in: CGRect(origin: .zero, size: size))
        }
        return TestPicture(name: "photo", image: image)
    }

    private static func draw(
        size: CGSize,
        actions: (UIGraphicsImageRendererContext) -> Void
    ) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image(actions: actions).cgImage!
    }

    private static func strokeLine(from start: CGPoint, to end: CGPoint, width: CGFloat) {
        let path = UIBezierPath()
        path.move(to: start)
        path.addLine(to: end)
        path.lineWidth = width
        path.stroke()
    }
}
