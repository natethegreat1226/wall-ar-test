import SwiftUI

/// Everything the developer view shows. PictureSession fills it four times a second.
struct DeveloperDetails {
    var points: [Vector] = []
    var path: [Vector] = []
    var boardCorners: [Vector] = []
    var pointsInView = 0
    var planes = 0
    var mapQuality = "none"
    var temperature = "cool"
    var distance: Float?
    var angle: Float?
    var correction: Float?
    /// Movement over the last 30 seconds, in millimetres. One value a second.
    var graph: [Float] = []
}

/// The panel with the room map, the numbers and the graph.
struct DeveloperView: View {
    @ObservedObject var session: PictureSession
    @State private var savedFile: SavedFile?
    @State private var reportWasCopied = false

    private struct SavedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                RoomMapView(details: session.details)
                    .frame(width: 150, height: 150)
                    .background(.black, in: RoundedRectangle(cornerRadius: 8))
                Text(numbers)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(nil) // The buttons around it are limited to one line.
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            MovementGraph(values: session.details.graph, label: graphLabel)
                .frame(height: 44)
            HStack {
                Button("Flag it") { session.flag() }
                Button(reportWasCopied ? "Copied" : "Copy report") { copyReport() }
                Button("Save data") {
                    savedFile = session.saveData().map { SavedFile(url: $0) }
                }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
        }
        .sheet(item: $savedFile) { ShareSheet(url: $0.url) }
    }

    private var graphLabel: String {
        session.mode == .paper ? "page correction, mm" : "correction by ARKit, mm"
    }

    private var numbers: String {
        let details = session.details
        var lines = [
            "ARKit \(session.trackingStatus)",
            "map \(details.mapQuality), \(details.points.count) points",
            "in view \(details.pointsInView), planes \(details.planes)",
            "aimed at \(session.target.rawValue), phone \(details.temperature)",
        ]
        if let distance = details.distance, let angle = details.angle {
            lines.append(String(format: "phone %.0f cm, %.0f°", distance * 100, angle))
        }
        if let correction = details.correction {
            lines.append(String(format: "ARKit moved %.1f mm", correction * 1000))
        }
        if session.pageLook.covered != nil {
            lines.append(String(format: "hand covers %.0f%%", session.pageLook.coveredShare * 100))
        }
        if session.mode == .paper {
            lines += pageNumbers
        }
        return lines.joined(separator: "\n")
    }

    private var pageNumbers: [String] {
        let look = session.pageLook
        guard let page = look.page else { return ["page: \(look.status.rawValue)"] }

        let size = look.isMeasured ? "measured" : "\(look.viewCount)/\(PageTracker.viewsNeeded) views"
        return [
            "page \(look.status.rawValue)",
            String(format: "%.1f x %.1f cm", page.width * 100, page.height * 100) + " \(size)",
            String(format: "edges %.0f%%, off %.1f px", look.edgesVisible * 100, look.mismatch),
            String(format: "shift %.1f mm, %.0f ms", look.shift * 1000, look.milliseconds),
        ]
    }

    private func copyReport() {
        UIPasteboard.general.string = session.reportText()
        reportWasCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            reportWasCopied = false
        }
    }
}

/// A 3D map of the points ARKit found, the phone's path and the picture.
/// Drag to turn it.
private struct RoomMapView: View {
    let details: DeveloperDetails
    @State private var turn = 0.6
    @State private var turnBeforeDrag = 0.6

    var body: some View {
        Canvas { context, size in
            let view = MapView(details: details, turn: turn, size: size)

            for point in details.points {
                context.fill(view.dot(at: point, radius: 1), with: .color(.blue))
            }
            context.stroke(view.line(through: details.path), with: .color(.orange), lineWidth: 1)
            if let phone = details.path.last {
                context.fill(view.dot(at: phone, radius: 4), with: .color(.orange))
            }
            if let first = details.boardCorners.first {
                let outline = view.line(through: details.boardCorners + [first])
                context.fill(outline, with: .color(.green.opacity(0.4)))
                context.stroke(outline, with: .color(.green), lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { turn = turnBeforeDrag + $0.translation.width / 60 }
                .onEnded { _ in turnBeforeDrag = turn }
        )
    }

    /// Turns places in the room into places on the small map.
    private struct MapView {
        private let middle: Vector
        private let scale: Double
        private let turn: Double
        private let size: CGSize

        init(details: DeveloperDetails, turn: Double, size: CGSize) {
            // Centre on the picture, or on the phone before anything is placed.
            let corners = details.boardCorners
            let middle = corners.isEmpty
                ? (details.path.last ?? .zero)
                : corners.reduce(.zero, +) / Float(corners.count)
            let phoneDistance = details.path.last.map { length($0 - middle) } ?? 1
            let reach = Double(max(0.4, phoneDistance * 1.3))

            self.middle = middle
            self.scale = min(size.width, size.height) / 2 / reach
            self.turn = turn
            self.size = size
        }

        private func place(_ point: Vector) -> CGPoint {
            let offset = point - middle
            let (x, y, z) = (Double(offset.x), Double(offset.y), Double(offset.z))
            let across = x * cos(turn) + z * sin(turn)
            let away = z * cos(turn) - x * sin(turn)
            return CGPoint(
                x: size.width / 2 + across * scale,
                y: size.height / 2 + (away * 0.45 - y * 0.9) * scale
            )
        }

        func dot(at point: Vector, radius: Double) -> Path {
            let center = place(point)
            return Path(ellipseIn: CGRect(
                x: center.x - radius, y: center.y - radius,
                width: radius * 2, height: radius * 2
            ))
        }

        func line(through points: [Vector]) -> Path {
            var path = Path()
            path.addLines(points.map(place))
            return path
        }
    }
}

/// How much the picture was corrected in each of the last 30 seconds.
private struct MovementGraph: View {
    let values: [Float]
    let label: String

    private var top: Float { max(2, values.max() ?? 0) }

    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.addLines(values.enumerated().map { index, value in
                CGPoint(
                    x: size.width * Double(index) / 29,
                    y: size.height * (1 - Double(value / top))
                )
            })
            context.stroke(path, with: .color(.green), lineWidth: 1.5)
        }
        .background(.black, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topLeading) {
            Text(String(format: "%@, top %.1f, last 30 s", label, top))
                .font(.system(size: 9, design: .monospaced))
                .padding(3)
        }
    }
}

/// Apple's own share window, to send or save a file.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
