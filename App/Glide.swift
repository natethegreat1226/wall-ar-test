import Foundation

/// Moves the shown picture to where the page is, in one smooth motion.
///
/// The page's place comes in steps, some tiny and some of several millimetres.
/// The further the picture is off, the faster it moves: a tiny correction takes
/// about half a second and can't be seen, a pushed page is followed at once.
/// There is no limit where one way of moving changes into another.
///
/// The page's place is known a moment late, because looking takes time. So while
/// it's being pushed, its speed tells where it is by now.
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
        /// Between these speeds, in metres a second, the page starts to count as
        /// being pushed.
        static let still: Float = 0.03
        static let pushed: Float = 0.09
        /// How much of the picture's way it makes in a second then.
        static let pushedPace: Float = 90
        /// A place older than this says nothing about where the page is by now.
        static let longestLead: Double = 0.08
    }

    /// The next picture jumps to its place, for example after placing it.
    mutating func reset() { shown = nil }

    /// Where to show the picture now. `reach` is half the page's diagonal, `speed`
    /// how the page moves in a second, and `seen` when it was at this place.
    mutating func next(
        towards seenPage: PicturePose, reach: Float, time: Double, speed: Shift = Shift(), seen: Double? = nil
    ) -> PicturePose {
        let share = ((speed.size - Limits.still) / (Limits.pushed - Limits.still)).clamped(to: 0...1)
        let push = share * share * (3 - 2 * share)
        let lead = time - (seen ?? time)
        // No news for a while: the page may have stopped long ago.
        let isFresh = lead > 0 && lead < Limits.longestLead * 2
        let page = push > 0 && isFresh
            ? (speed * (push * Float(min(lead, Limits.longestLead)))).applied(to: seenPage) : seenPage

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
            + push * Limits.pushedPace
        let part = 1 - Float(exp(Double(-speed) * passed))
        var new = old
        new.center += (page.center - old.center) * part
        new.right += (page.right - old.right) * part
        new.up += (page.up - old.up) * part
        new.normal += (page.normal - old.normal) * part
        new = new.straightened
        shown = new
        return new
    }
}

private extension Float {
    func clamped(to range: ClosedRange<Float>) -> Float { Swift.min(range.upperBound, Swift.max(range.lowerBound, self)) }
}
