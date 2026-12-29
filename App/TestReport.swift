import Foundation

/// Keeps notes during a test and turns them into text that can be pasted
/// into the project chat. Distances come in as metres and are written as cm.
struct TestReport {
    /// What the app saw at one moment. One is kept for every second.
    struct Sample: Codable {
        var time: TimeInterval
        var tracking: String
        var surface: String
        var featurePoints: Int
        /// The next three are nil until a picture is on the wall.
        var distance: Float?
        var angle: Float?
        /// How far ARKit has moved the picture since it was placed.
        var correction: Float?
        /// How warm the phone is. A hot phone slows down.
        var temperature: String?
        /// How busy the app keeps the processor, in percent of one core.
        var processor: Int?
        /// The share of the page or picture that a hand covers, from 0 to 1.
        var covered: Float?
        /// Whether the picture could be seen, such as "shows" or "hand hides 12%".
        var pictureState: String?
        /// Only on a wall: how many of its details agree, how many are known, and
        /// the correction they ask for, in metres.
        var wall: WallSample?
        /// Only in paper mode, once the page is found.
        var page: PageSample?
    }

    struct WallSample: Codable {
        var matches: Int
        var details: Int
        var shift: Float
    }

    /// How well the page was followed at one moment.
    struct PageSample: Codable {
        var status: String
        /// The share of the page's edges that was visible, from 0 to 1.
        var edgesVisible: Float
        /// The last correction, in metres.
        var shift: Float
        /// The distance between the page's sides and the edges, in pixels.
        var mismatch: Float
        /// The time one look took.
        var milliseconds: Double
    }

    struct Event: Codable {
        var time: TimeInterval
        var text: String
    }

    private(set) var samples: [Sample] = []
    private(set) var events: [Event] = []
    /// The result of every "Check drift", in metres.
    private(set) var driftChecks: [Float] = []

    /// The timeline shows this many seconds. The summary covers the whole test.
    private let timelineLength: TimeInterval = 90

    mutating func add(_ sample: Sample) {
        samples.append(sample)
    }

    mutating func addEvent(_ text: String, at time: TimeInterval) {
        events.append(Event(time: time, text: text))
    }

    mutating func addDriftCheck(_ drift: Float, at time: TimeInterval) {
        driftChecks.append(drift)
        addEvent("drift check: \(centimetres(drift)) cm off", at: time)
    }

    func text(device: String, picture: String) -> String {
        var lines = [
            "AR VISION TEST REPORT, version 5",
            "device: \(device)",
            "picture: \(picture)",
            "length: \(Int(samples.last?.time ?? 0)) s",
            "tracking: \(trackingSummary)",
            "drift checks: \(driftSummary)",
            "biggest correction by ARKit: \(largestCorrection)",
            "page: \(pageSummary)",
            "phone: \(samples.last?.temperature ?? "unknown"), processor \(processorSummary)",
            "",
            "EVENTS (seconds from the start)",
        ]
        lines += events.map { "\(seconds($0.time)) \($0.text)" }
        lines += [
            "",
            "TIMELINE: sec, tracking, aimed at, points, distance cm, angle, correction cm"
                + " | hand % | picture | wall details, shift mm | page, edges seen, shift mm, off px, ms",
        ]
        lines += recentSamples.map(timelineLine)
        return lines.joined(separator: "\n")
    }

    /// How much the picture was corrected, in millimetres, one value a second.
    func recentMovement(seconds: Int) -> [Float] {
        samples.suffix(seconds).map { (($0.page?.shift ?? $0.wall?.shift ?? $0.correction) ?? 0) * 1000 }
    }

    /// Everything that was recorded, as a JSON file.
    func data(device: String, picture: String, roomPoints: [Vector], phonePath: [Vector]) -> Data? {
        struct File: Encodable {
            var version = 5
            var device: String
            var picture: String
            var samples: [Sample]
            var events: [Event]
            var driftChecks: [Float]
            /// Places in metres. The second number is the height.
            var roomPoints: [[Float]]
            var phonePath: [[Float]]
        }
        let file = File(
            device: device,
            picture: picture,
            samples: samples,
            events: events,
            driftChecks: driftChecks,
            roomPoints: roomPoints.map { [$0.x, $0.y, $0.z] },
            phonePath: phonePath.map { [$0.x, $0.y, $0.z] }
        )
        return try? JSONEncoder().encode(file)
    }

    // MARK: - Summary lines

    private var processorSummary: String {
        let loads = samples.compactMap(\.processor).sorted()
        return loads.isEmpty ? "unknown" : "typical \(loads[loads.count / 2])%, most \(loads.last!)% of one core"
    }

    private var trackingSummary: String {
        guard !samples.isEmpty else { return "no data" }

        let counts = Dictionary(grouping: samples, by: \.tracking).mapValues(\.count)
        return counts
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .map { "\($0.key) \(Int((100 * Double($0.value) / Double(samples.count)).rounded()))%" }
            .joined(separator: ", ")
    }

    private var driftSummary: String {
        guard let worst = driftChecks.max() else { return "none" }

        let middle = driftChecks.sorted()[driftChecks.count / 2]
        return "\(driftChecks.count), typical \(centimetres(middle)) cm, worst \(centimetres(worst)) cm"
    }

    private var largestCorrection: String {
        guard let largest = samples.compactMap(\.correction).max() else { return "no picture placed" }
        return "\(centimetres(largest)) cm"
    }

    private var pageSummary: String {
        let pages = samples.compactMap(\.page)
        guard !pages.isEmpty else { return "not used" }

        let holding = pages.filter { $0.status == PageTracker.Status.holding.rawValue }.count
        let shifts = pages.map(\.shift).sorted()
        let times = pages.map(\.milliseconds).sorted()
        return "covered \(100 * holding / pages.count)% of the time, "
            + String(format: "typical shift %.1f mm, most %.1f mm, typical look %.0f ms",
                     shifts[shifts.count / 2] * 1000, shifts.last! * 1000, times[times.count / 2])
    }

    private var recentSamples: ArraySlice<Sample> {
        guard let last = samples.last else { return [] }
        return samples.drop { $0.time < last.time - timelineLength }
    }

    private func timelineLine(_ sample: Sample) -> String {
        let columns = [
            seconds(sample.time),
            sample.tracking,
            sample.surface,
            String(sample.featurePoints),
            sample.distance.map { String(format: "%.0f", $0 * 100) } ?? "-",
            sample.angle.map { String(format: "%.0f", $0) } ?? "-",
            sample.correction.map(centimetres) ?? "-",
        ]
        let hand = sample.covered.map { String(format: " | hand %.0f%%", $0 * 100) } ?? ""
        let picture = sample.pictureState.map { " | \($0)" } ?? ""
        let wall = sample.wall.map {
            String(format: " | wall %d of %d, %.1f", $0.matches, $0.details, $0.shift * 1000)
        } ?? ""
        let page = sample.page.map {
            String(format: " | %@, %.0f%%, %.1f, %.1f, %.0f",
                   $0.status, $0.edgesVisible * 100, $0.shift * 1000, $0.mismatch, $0.milliseconds)
        }
        return columns.joined(separator: ", ") + hand + picture + wall + (page ?? "")
    }

    private func seconds(_ time: TimeInterval) -> String {
        String(format: "%.0f", time)
    }

    private func centimetres(_ metres: Float) -> String {
        String(format: "%.1f", metres * 100)
    }
}
