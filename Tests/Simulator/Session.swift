import Foundation

/// Random numbers that are the same for the same start.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func between(_ low: Float, _ high: Float) -> Float { Float.random(in: low...high, using: &self) }
    mutating func chance(_ share: Float) -> Bool { between(0, 1) < share }
}

/// A phone at `position` that looks at `target`.
func camera(from position: Vector, to target: Vector) -> CameraView {
    let forward = normalized(target - position)
    let right = normalized(cross(forward, Vector(0, 1, 0)))
    return CameraView(
        position: position, right: right, down: cross(forward, right), forward: forward,
        focalLength: Pixel(1450, 1450), opticalCenter: Pixel(960, 720)
    )
}

struct Session {
    struct Result {
        var line: String
        var isBad: Bool
    }

    let number: Int
    /// Dim light, other sheets on the table, long pushes, and looking away.
    let isHard: Bool
    var dice: Dice
    var room: Room
    let isOnStand: Bool
    /// Where the page is pushed to, when, and for how long.
    typealias Push = (right: Float, up: Float, turn: Float, start: Float, length: Float)
    let push: Push?
    /// More pushes after the first one.
    private(set) var laterPushes: [Push] = []
    /// When the phone looks somewhere else.
    private(set) var glance: ClosedRange<Float>?
    let hasHand: Bool
    /// From 1.5 seconds on, a corner is folded or lifted.
    var cornerChange: Corner?
    /// The share of the page's length that is missing when it's first found.
    var missingAtStart: Float = 0

    init(number: Int, isHard: Bool = false) {
        self.number = number
        self.isHard = isHard
        dice = Dice(state: UInt64(number) &* 7919 &+ 17)
        for _ in 0..<4 { _ = dice.next() }
        room = Room(dice: &dice)
        isOnStand = dice.chance(0.7)
        hasHand = dice.chance(0.85)
        if dice.chance(0.6) {
            // As many small pushes as large ones.
            let distance = 0.003 * Float(pow(40, Double(dice.between(0, 1))))
            let direction = Double(dice.between(0, 2 * .pi))
            push = (
                distance * Float(cos(direction)), distance * Float(sin(direction)),
                dice.between(-1, 1) * min(0.35, distance * 4), dice.between(3, 5), dice.between(0.25, 0.9)
            )
        } else {
            push = nil
        }
        if isHard { makeHard() }
    }

    private mutating func makeHard() {
        room.makeDim(dice: &dice)
        var time = dice.between(6, 7)
        for _ in 0..<Int(dice.between(0, 3)) {
            let distance = 0.01 * Float(pow(15, Double(dice.between(0, 1))))
            let direction = Double(dice.between(0, 2 * .pi))
            let length = dice.between(0.3, 2.5)
            laterPushes.append((
                distance * Float(cos(direction)), distance * Float(sin(direction)),
                dice.between(-1, 1) * min(0.6, distance * 5), time, length
            ))
            time += length + dice.between(0.5, 2.5)
        }
        if dice.chance(0.5) { glance = 1...dice.between(1.5, 2.5) }
    }

    private var pushes: [Push] { (push.map { [$0] } ?? []) + laterPushes }

    private func pagePlace(at time: Float) -> Page {
        var page = room.page
        for push in pushes {
            let part = min(1, max(0, (time - push.start) / push.length))
            let done = part * part * (3 - 2 * part)
            page.pose = (Shift(right: push.right, up: push.up, turn: push.turn) * done).applied(to: page.pose)
        }
        return page
    }

    /// Where the hand is, in metres on the page. It draws strokes, rests, and
    /// sometimes leaves. It pushes the paper at its lower right side.
    private func hand(at time: Float, page: Page, phase: Float) -> Hand? {
        if pushes.contains(where: { time > $0.start - 0.3 && time < $0.start + $0.length + 0.2 }) {
            return Hand(tip: SIMD2(page.width * 0.42, -page.height * 0.25), isPen: false)
        }
        guard hasHand else { return nil }
        let slow = Double(time * 0.35 + phase)
        guard sin(slow * 1.7) > -0.75 else { return nil }
        let quick = Double(time * 5 + phase)
        return Hand(tip: SIMD2(
            page.width * 0.35 * Float(sin(slow)) + 0.012 * Float(sin(quick)),
            page.height * 0.35 * Float(cos(slow * 0.8)) + 0.012 * Float(cos(quick * 1.3))
        ), isPen: true)
    }

    mutating func play(showsLooks: Bool) -> Result {
        let target = Vector(dice.between(-0.02, 0.02), 0, dice.between(-0.02, 0.02))
        let height = dice.between(0.32, 0.48)
        let away = dice.between(0.1, 0.32)
        let around = dice.between(-0.6, 0.6)
        let phase = dice.between(0, 6)

        func place(_ angle: Float, _ height: Float, _ away: Float) -> Vector {
            Vector(away * Float(sin(Double(angle))), height, away * Float(cos(Double(angle))))
        }

        // ARKit's own errors: a slow drift, and a little trembling.
        let drift = (0..<3).map { _ in dice.between(-0.0012, 0.0012) }
        var tracker = PageTracker()
        var time: Float = 0
        var wasTouched = false
        var looks: [(time: Float, error: Float)] = []
        var longestLook = 0.0

        func measured(_ camera: CameraView, dice: inout Dice) -> CameraView {
            var result = camera
            let part = Float(sin(Double(time) * 0.4))
            result.position += Vector(drift[0], drift[1], drift[2]) * part
            result.position += Vector(dice.between(-1, 1), dice.between(-1, 1), dice.between(-1, 1)) * 0.0002
            return result
        }

        // The page is found from rough corners, and scanned from four sides.
        let front = camera(from: place(around, height, away), to: target)
        var rough = room.page
        rough.pose = Shift(right: dice.between(-0.004, 0.004), up: dice.between(-0.004, 0.004), turn: dice.between(-0.02, 0.02))
            .applied(to: rough.pose)
        rough.pose.center.y += dice.between(-0.003, 0.003)
        rough.width *= dice.between(0.98, 1.02)
        rough.height *= dice.between(0.98, 1.02)
        rough.pose.center += rough.pose.up * (-rough.height * missingAtStart / 2)
        rough.height *= 1 - missingAtStart
        room.film(front, page: room.page, hand: nil, dice: &dice)
        let start = measured(front, dice: &dice)
        guard room.withImage({ tracker.start(with: rough, image: $0, camera: start) }) else {
            return Result(line: "\(number) NOT FOUND | \(room.name)", isBad: true)
        }
        let stops: [(Float, Float, Float)] = [
            (around, height, away), (-0.9, 0.36, 0.3), (0, 0.5, 0.06), (0.9, 0.36, 0.3), (0, 0.33, 0.34), (around, height, away),
        ]
        for step in 1..<stops.count {
            for part in 1...8 {
                time += 0.1
                let share = Float(part) / 8
                let (a, b) = (stops[step - 1], stops[step])
                let view = camera(from: place(
                    a.0 + (b.0 - a.0) * share, a.1 + (b.1 - a.1) * share, a.2 + (b.2 - a.2) * share
                ), to: target)
                room.film(view, page: room.page, hand: nil, dice: &dice)
                let seen = measured(view, dice: &dice)
                room.withImage { tracker.follow(image: $0, camera: seen, time: Double(time)) }
            }
        }
        let isMeasured = tracker.isMeasured
        let sizeError = tracker.page.map {
            min(max(abs($0.width - room.page.width), abs($0.height - room.page.height)),
                max(abs($0.width - room.page.height), abs($0.height - room.page.width))) * 1000
        } ?? .infinity

        // Then somebody draws, normally for eight seconds.
        let begin = time
        for look in 0..<((isHard ? 16 : secondsOfDrawing) * 10) {
            let now = Float(look) * 0.1
            time = begin + now
            let page = pagePlace(at: now)
            var position = place(around, height, away)
            if !isOnStand {
                position += Vector(
                    0.012 * Float(sin(Double(now) * 1.1)), 0.008 * Float(sin(Double(now) * 0.8)),
                    0.012 * Float(cos(Double(now) * 0.9)) - 0.012
                )
            }
            var aim = target
            if let glance {
                // Half a second to look away, and as long to come back.
                let part = min(1, max(0, min((now - glance.lowerBound) / 0.5, (glance.upperBound + 0.5 - now) / 0.5)))
                aim += Vector(0.7, 0, -0.3) * part
            }
            let view = camera(from: position, to: aim)
            let hand = hand(at: now, page: page, phase: phase)
            // In dim light a picture takes about a thirtieth of a second.
            let before = pagePlace(at: now - 0.033)
            let motion = isHard ? length(page.pose.center - before.pose.center) : 0
            room.bentCorner = now >= 1.5 ? cornerChange : nil
            let share = room.film(view, page: page, hand: hand, motion: motion, dice: &dice)
            let seen = measured(view, dice: &dice)
            let clock = Date()
            room.withImage {
                tracker.follow(image: $0, camera: seen, time: Double(time), isTouched: wasTouched)
            }
            longestLook = max(longestLook, Date().timeIntervalSince(clock) * 1000)
            wasTouched = share > 0.004
            let error = tracker.page.map { offset(of: $0, seenBy: seen, from: page, filmedBy: view) } ?? .infinity
            looks.append((now, error))
            if showsLooks {
                print(String(format: "  %.1f s off %.1f mm, %@ %@, hand %.3f, shift %.1f, marks", now, error, "\(tracker.status)", "\(tracker.sides.map(\.points.count))", share, tracker.lastShift * 1000), tracker.marksInfo)
            }
        }

        // The push itself and the second after it are judged on their own.
        var back: Float?
        for (index, push) in pushes.enumerated() {
            let end = push.start + push.length
            let next = index + 1 < pushes.count ? pushes[index + 1].start : .infinity
            back = max(back ?? 0, (looks.last { $0.time > end && $0.time < next && $0.error > 3 }?.time ?? end) - end)
        }
        let calm = looks.filter { look in
            if let glance, look.time > glance.lowerBound - 0.1, look.time < glance.upperBound + 1.5 { return false }
            return !pushes.contains { look.time >= $0.start && look.time <= $0.start + $0.length + 1 }
        }.map(\.error).sorted()
        // While it's pushed, the picture has to stay near the paper.
        let pushed = looks.filter { look in
            pushes.contains { look.time >= $0.start && look.time <= $0.start + $0.length }
        }
        let lost = pushed.isEmpty ? 0 : pushed.filter { $0.error > 10 }.count * 100 / pushed.count
        let typical = calm[calm.count / 2]
        let most = calm[calm.count * 95 / 100]
        let pushText = push.map { String(format: "push %.0f mm, back after %.1f s", (Shift(right: $0.right, up: $0.up).size) * 1000, back!) } ?? String(format: "no push, back after %.1f s", back ?? 0)
        let verdict = typical > 3 || most > 5 ? "BAD " : (back ?? 0) > 1 ? "SLOW" : "ok  "
        let line = String(
            format: "%d %@ typical %.1f, 95%% under %.1f, last %.1f mm, size %.1f mm off, %@, look %.0f ms | ",
            number, verdict, typical, most, looks.last!.error, sizeError, isMeasured ? "measured" : "NOT MEASURED", longestLook
        ) + pushText + " | " + (isOnStand ? "stand" : "held") + (hasHand ? ", hand" : ", no hand") + " | " + room.name
            + (isHard ? " | \(pushes.count) pushes, off during \(lost)% of them" + (glance == nil ? "" : ", looked away") : "")
        return Result(line: line, isBad: typical > 3 || most > 5)
    }

    /// How far the picture is from the paper on the screen, in millimetres.
    /// Half a turn doesn't matter here.
    private func offset(of page: Page, seenBy camera: CameraView, from truth: Page, filmedBy real: CameraView) -> Float {
        let shown = page.corners.compactMap { camera.pixel(of: $0) }
        let right = truth.corners.compactMap { real.pixel(of: $0) }
        guard shown.count == 4, right.count == 4 else { return .infinity }
        let size = truth.corners.map { length($0 - real.position) }.reduce(0, +) / 4 / real.focalLength.x * 1000
        return (0..<4).map { turn in
            (0..<4).map { corner -> Float in
                let d = shown[(corner + turn) % 4] - right[corner]
                return (d * d).sum().squareRoot() * size
            }.max()!
        }.min()!
    }
}
