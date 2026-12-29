import Foundation

/// Enlarges what the screen shows. The camera doesn't zoom, so the app still
/// sees the whole page with all its corners.
struct ViewZoom: Equatable {
    static let most: CGFloat = 5

    private(set) var scale: CGFloat = 1
    /// How far the enlarged view is moved, in points on the screen.
    private(set) var offset = CGPoint.zero

    var isOn: Bool { scale > 1.01 }

    /// - Parameter point: the place on the screen that stays where it is, from
    ///   the screen's middle.
    mutating func enlarge(by factor: CGFloat, around point: CGPoint, screen: CGSize) {
        let new = min(Self.most, max(1, scale * factor))
        let change = new / scale
        offset.x = point.x - (point.x - offset.x) * change
        offset.y = point.y - (point.y - offset.y) * change
        scale = new
        stayInside(screen)
    }

    /// Enlarges a place and brings it to the screen's middle.
    /// - Parameter place: from the middle of the view as it is without zoom.
    mutating func show(_ place: CGPoint, scale newScale: CGFloat, screen: CGSize) {
        scale = min(Self.most, max(1, newScale))
        offset = CGPoint(x: -place.x * scale, y: -place.y * scale)
        stayInside(screen)
    }

    mutating func move(by change: CGPoint, screen: CGSize) {
        offset.x += change.x
        offset.y += change.y
        stayInside(screen)
    }

    /// No empty rim may show.
    private mutating func stayInside(_ screen: CGSize) {
        let (mostX, mostY) = ((scale - 1) * screen.width / 2, (scale - 1) * screen.height / 2)
        offset.x = min(mostX, max(-mostX, offset.x))
        offset.y = min(mostY, max(-mostY, offset.y))
    }
}
