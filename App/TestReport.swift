import Foundation

/// Keeps notes during a test and turns them into text that can be pasted
/// into the project chat. Distances come in as metres and are written as cm.
struct TestReport {
    /// What the app saw at one moment. One is kept for every second.
    struct Sample {
        var time: TimeInterval
        var tracking: String
        var surface: String
        var featurePoints: Int
        /// The next three are nil until a picture is on the wall.
        var distance: Float?
        var angle: Float?
        /// How far ARKit has moved the picture since it was placed.
        var correction: Float?
    }

    struct Event {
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
            "WALL AR TEST REPORT, version 1",
            "device: \(device)",
            "picture: \(picture)",
            "length: \(Int(samples.last?.time ?? 0)) s",
            "tracking: \(trackingSummary)",
            "drift checks: \(driftSummary)",
            "biggest correction by ARKit: \(largestCorrection)",
            "",
            "EVENTS (seconds from the start)",
        ]
        lines += events.map { "\(seconds($0.time)) \($0.text)" }
        lines += ["", "TIMELINE: sec, tracking, aimed at, points, distance cm, angle, correction cm"]
        lines += recentSamples.map(timelineLine)
        return lines.joined(separator: "\n")
    }

    // MARK: - Summary lines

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
        return columns.joined(separator: ", ")
    }

    private func seconds(_ time: TimeInterval) -> String {
        String(format: "%.0f", time)
    }

    private func centimetres(_ metres: Float) -> String {
        String(format: "%.1f", metres * 100)
    }
}
