import Foundation

/// Moves the shown picture to where the page is, in one smooth motion.
///
/// The page's place comes in steps, some tiny and some of several millimetres.
/// The further the picture is off, the faster it moves: a tiny correction takes
/// about half a second and can't be seen, a pushed page is followed at once.
/// There is no limit where one way of moving changes into another.
struct Glide {
    private var shown: PicturePose?
    private var lastTime = 0.0

    private enum Limits {
        /// Seconds in which a tiny correction is mostly made.
        static let calmTime: Float = 0.2
        /// At this distance the picture moves twice as fast, in metres.
        static let calmDistance: Float = 0.003
        /// After a longer gap the picture goes straight to its place.
        static let longestGap = 0.3
        /// Halfway between two frames, nobody sees a difference this small.
        static let nothing: Float = 0.00002
    }

    /// The next picture jumps to its place, for example after placing it.
    mutating func reset() { shown = nil }

    /// Where to show the picture now. `reach` is half the page's diagonal.
    mutating func next(towards page: PicturePose, reach: Float, time: Double) -> PicturePose {
        let passed = time - lastTime
        lastTime = time
        guard let old = shown, passed > 0, passed < Limits.longestGap else {
            shown = page
            return page
        }
        let turn = length(page.right - old.right) + length(page.up - old.up)
        let distance = length(page.center - old.center) + turn * reach
        guard distance > Limits.nothing else {
            shown = page
            return page
        }
        let speed = (1 + (distance / Limits.calmDistance) * (distance / Limits.calmDistance)) / Limits.calmTime
        let share = 1 - Float(exp(Double(-speed) * passed))
        var new = old
        new.center += (page.center - old.center) * share
        new.right += (page.right - old.right) * share
        new.up += (page.up - old.up) * share
        new.normal += (page.normal - old.normal) * share
        new = new.straightened
        shown = new
        return new
    }
}
