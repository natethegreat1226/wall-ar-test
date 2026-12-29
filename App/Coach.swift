import Foundation

/// Gives one short tip when something makes the picture less steady.
/// It only speaks up while a picture is in place.
struct Coach {
    struct Situation {
        var isOnPaper: Bool
        /// ARKit's estimate. A normally lit room is about 1000.
        var light: Float?
        /// Degrees away from looking straight at the picture.
        var angle: Float?
        /// Metres between the phone and the picture.
        var distance: Float?
        var isHot = false
    }

    private(set) var tip: String?
    private var nextTip: String?

    /// A tip changes only when it's the same twice in a row, so that the text
    /// doesn't flicker at a limit.
    mutating func update(_ situation: Situation) {
        let newTip = Self.tip(for: situation)
        if newTip == nextTip {
            tip = newTip
        }
        nextTip = newTip
    }

    mutating func reset() {
        self = Coach()
    }

    static func tip(for situation: Situation) -> String? {
        if let light = situation.light, light < 100 {
            return "It's dark here. Turn on a lamp or the light at the right."
        }
        if let angle = situation.angle, angle > 68 {
            return situation.isOnPaper
                ? "You see the page from very low. Hold the phone higher."
                : "You see the surface from the side. Step more in front of it."
        }
        if situation.isOnPaper, let distance = situation.distance, distance > 0.9 {
            return "The page is far away. Come closer than 90 cm."
        }
        if situation.isHot {
            return "The phone is hot, so it checks less often. Let it cool down a bit."
        }
        return nil
    }
}
