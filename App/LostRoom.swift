import Foundation

/// Decides when to give up on a room that ARKit doesn't recognize again.
///
/// After an interruption, such as a phone call, ARKit looks for the place where
/// it was before. That can take forever, and no page can be found meanwhile.
struct LostRoom {
    enum Work {
        /// Nothing would get lost with a new map of the room.
        case nothing
        case page
        /// A picture on a wall can't be found again without the old map.
        case wall
    }

    enum Advice {
        case wait
        /// Begin a new map of the room.
        case startFresh
        /// Leave it to the person, because their work would be lost.
        case ask
    }

    /// Long enough for ARKit when the phone still points at the same place.
    /// That took 1 to 2 seconds on an iPhone 16.
    static let patienceWithPage = 5.0
    static let patienceWithWall = 10.0

    private var lostSince: Double?

    mutating func update(isLost: Bool, work: Work, time: Double) -> Advice {
        guard isLost else {
            lostSince = nil
            return .wait
        }
        let since = lostSince ?? time
        lostSince = since
        switch work {
        case .nothing:
            return .startFresh
        case .page:
            return time - since > Self.patienceWithPage ? .startFresh : .wait
        case .wall:
            return time - since > Self.patienceWithWall ? .ask : .wait
        }
    }
}
