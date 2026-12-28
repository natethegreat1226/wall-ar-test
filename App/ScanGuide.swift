import SwiftUI

/// What the scan drawing shows. It's apart from the session, so that a moving
/// phone only redraws this drawing and not all the buttons.
@MainActor
final class ScanModel: ObservableObject {
    @Published var state = PageScan.State()
    /// Where the phone is right now, seen from the page.
    @Published var phone: PageScan.Direction?
}

/// The page on the table with the four places to look at it from. Places turn
/// yellow when their view is saved, and a small phone shows where the real one is.
struct ScanGuide: View {
    @ObservedObject var model: ScanModel
    let onSkip: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            ScanDrawing(state: model.state, phone: model.phone)
                .frame(height: 176)
                .accessibilityElement()
                .accessibilityLabel("Views of the page")
                .accessibilityValue(spokenState)
            HStack {
                Text("\(model.state.doneZones.count) of \(PageScan.Zone.allCases.count) saved")
                    .foregroundStyle(.yellow)
                    .monospacedDigit()
                Text(model.state.isAtOpenZone ? "Hold still, it takes the picture itself" : "Follow the dashed line")
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity)
                Button("Skip", action: onSkip)
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, minHeight: 32)
                    .accessibilityHint("Goes on without the other views")
            }
            .font(.system(size: 14))
        }
    }

    private var spokenState: String {
        PageScan.Zone.allCases
            .map { "\($0.name): \(model.state.doneZones.contains($0) ? "saved" : "open")" }
            .joined(separator: ", ")
    }
}

/// The same drawing in small, for a corner of the camera view while a panel
/// is open. A tap brings the large one back.
struct SmallScanGuide: View {
    @ObservedObject var model: ScanModel
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 0) {
                ScanDrawing(state: model.state, phone: model.phone, scale: 0.62)
                    .frame(width: 196, height: 100)
                Text("\(model.state.doneZones.count) of \(PageScan.Zone.allCases.count) saved")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.yellow)
            }
            .padding(6)
            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Views of the page, \(model.state.doneZones.count) of 4 saved")
        .accessibilityHint("Closes the panel and shows the large drawing")
    }
}

private struct ScanDrawing: View {
    let state: PageScan.State
    let phone: PageScan.Direction?
    var scale: CGFloat = 1

    /// The table is a flat circle seen from the front and a little from above.
    /// The phone moves on a dome over it.
    private struct Dome {
        let middle: CGPoint
        let width: CGFloat
        let depth: CGFloat
        let height: CGFloat

        init(in size: CGSize, scale: CGFloat) {
            // The labels at the sides need their room, also in the small drawing.
            width = min(size.width / 2 - 34, 135 * scale)
            depth = width * 0.3
            height = width * 0.68
            middle = CGPoint(x: size.width / 2, y: height + 16 * scale)
        }

        func place(around: Float, down: Float) -> CGPoint {
            let turn = CGFloat(around) * .pi / 180
            let tilt = CGFloat(down) * .pi / 180
            return CGPoint(
                x: middle.x + width * sin(tilt) * sin(turn),
                y: middle.y + depth * sin(tilt) * cos(turn) - height * cos(tilt)
            )
        }

        /// A line along the dome between two directions.
        func line(from start: PageScan.Direction, to end: PageScan.Direction) -> Path {
            Path { path in
                path.addLines((0...24).map { step in
                    let share = Float(step) / 24
                    return place(
                        around: start.around + (end.around - start.around) * share,
                        down: start.down + (end.down - start.down) * share
                    )
                })
            }
        }
    }

    private let open = Color(white: 0.32)
    private let started = Color.yellow.opacity(0.35)

    var body: some View {
        Canvas { context, size in
            let dome = Dome(in: size, scale: scale)
            drawTable(dome, in: context)
            for zone in PageScan.Zone.allCases {
                draw(zone, on: dome, in: context)
            }
            drawWay(on: dome, in: context)
            drawPhone(on: dome, in: context)
        }
    }

    private func drawTable(_ dome: Dome, in context: GraphicsContext) {
        let table = CGRect(
            x: dome.middle.x - dome.width, y: dome.middle.y - dome.depth,
            width: dome.width * 2, height: dome.depth * 2
        )
        context.fill(Path(ellipseIn: table), with: .color(Color(white: 0.13)))

        // The sheet's lower side faces the front, as on the real table.
        let sheet = Path { path in
            path.addLines([
                CGPoint(x: dome.middle.x - 15 * scale, y: dome.middle.y - 10 * scale),
                CGPoint(x: dome.middle.x + 15 * scale, y: dome.middle.y - 10 * scale),
                CGPoint(x: dome.middle.x + 19 * scale, y: dome.middle.y + 11 * scale),
                CGPoint(x: dome.middle.x - 19 * scale, y: dome.middle.y + 11 * scale),
            ])
            path.closeSubpath()
        }
        context.fill(sheet, with: .color(Color(white: 0.95)))

        let left = PageScan.Direction(around: -90, down: 90)
        let right = PageScan.Direction(around: 90, down: 90)
        let top = PageScan.Direction(around: -90, down: 0)
        let topFromRight = PageScan.Direction(around: 90, down: 0)
        for half in [dome.line(from: left, to: top), dome.line(from: right, to: topFromRight)] {
            context.stroke(half, with: .color(open), lineWidth: 1)
        }
    }

    private func draw(_ zone: PageScan.Zone, on dome: Dome, in context: GraphicsContext) {
        let isDone = state.doneZones.contains(zone)
        let isCurrent = state.current == zone && !isDone
        let share = isDone ? 1 : (isCurrent ? state.progress : 0)
        let color = isDone ? Color.yellow : (isCurrent ? started : open)

        if zone == .above {
            let middle = dome.place(around: 0, down: 0)
            let ring = Path(ellipseIn: circle(around: middle, radius: 12 * scale))
            context.fill(ring, with: .color(isDone ? .yellow : .black))
            context.stroke(ring, with: .color(color), lineWidth: 3 * scale)
            if share > 0, !isDone {
                let part = Path { path in
                    path.addArc(
                        center: middle, radius: 12 * scale, startAngle: .degrees(-90),
                        endAngle: .degrees(-90 + 360 * Double(share)), clockwise: false
                    )
                }
                context.stroke(part, with: .color(.yellow), lineWidth: 3 * scale)
            }
            if isDone {
                context.draw(checkmark(.black), at: middle)
            }
            context.draw(label(zone), at: CGPoint(x: middle.x + 20 * scale, y: middle.y), anchor: .leading)
            return
        }

        let arc = zone.arc
        let thick = StrokeStyle(lineWidth: 10 * scale, lineCap: .round)
        context.stroke(
            dome.line(from: .init(around: arc.start, down: 90), to: .init(around: arc.end, down: 90)),
            with: .color(color), style: thick
        )
        if share > 0, !isDone {
            let end = arc.start + (arc.end - arc.start) * share
            context.stroke(
                dome.line(from: .init(around: arc.start, down: 90), to: .init(around: end, down: 90)),
                with: .color(.yellow), style: thick
            )
        }

        let middle = dome.place(around: (arc.start + arc.end) / 2, down: 90)
        if isDone {
            context.draw(checkmark(.black, size: 8), at: middle)
        }
        switch zone {
        case .left: context.draw(label(zone), at: CGPoint(x: middle.x - 12 * scale, y: middle.y), anchor: .trailing)
        case .right: context.draw(label(zone), at: CGPoint(x: middle.x + 12 * scale, y: middle.y), anchor: .leading)
        default: context.draw(label(zone), at: CGPoint(x: middle.x, y: middle.y + 15 * scale))
        }
    }

    /// A dashed line from the phone to the place where it should go next.
    private func drawWay(on dome: Dome, in context: GraphicsContext) {
        guard let phone, !state.isAtOpenZone, let next = state.nextZone else { return }
        var goal = next.middle
        if next == .above { goal.around = phone.around } // Straight up, not around.
        // The short way around the table.
        if goal.around - phone.around > 180 { goal.around -= 360 }
        if goal.around - phone.around < -180 { goal.around += 360 }
        context.stroke(
            dome.line(from: phone, to: goal), with: .color(.yellow),
            style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])
        )
        if next != .above {
            let end = dome.place(around: goal.around, down: goal.down)
            context.stroke(
                Path(ellipseIn: circle(around: end, radius: 6 * scale)),
                with: .color(.yellow), lineWidth: 1.5
            )
        }
    }

    private func drawPhone(on dome: Dome, in context: GraphicsContext) {
        guard let phone else { return }
        let place = dome.place(around: phone.around, down: min(phone.down, 90))
        let sight = Path { path in
            path.move(to: place)
            path.addLine(to: dome.middle)
        }
        context.stroke(sight, with: .color(.white.opacity(0.35)), lineWidth: 1)

        let body = Path(
            roundedRect: CGRect(
                x: place.x - 6 * scale, y: place.y - 10 * scale, width: 12 * scale, height: 20 * scale
            ),
            cornerRadius: 3 * scale
        )
        context.fill(body, with: .color(.black))
        context.stroke(body, with: .color(.white), lineWidth: 2)
    }

    private func circle(around middle: CGPoint, radius: CGFloat) -> CGRect {
        CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2)
    }

    private func label(_ zone: PageScan.Zone) -> Text {
        Text(zone.name)
            .font(.system(size: max(10, 13 * scale), weight: .semibold))
            .foregroundColor(
                state.doneZones.contains(zone) ? .yellow : (zone == state.wantedZone ? .white : .gray)
            )
    }

    private func checkmark(_ color: Color, size: CGFloat = 12) -> Text {
        Text(Image(systemName: "checkmark"))
            .font(.system(size: size * scale, weight: .heavy))
            .foregroundColor(color)
    }
}

private extension PageScan.Zone {
    /// The part of the table's edge that stands for this zone, in degrees.
    var arc: (start: Float, end: Float) {
        switch self {
        case .front, .above: return (-20, 20)
        case .left: return (-52, -112)
        case .right: return (52, 112)
        }
    }

    /// The best place for the phone.
    var middle: PageScan.Direction {
        switch self {
        case .front: return .init(around: 0, down: 45)
        case .left: return .init(around: -80, down: 45)
        case .right: return .init(around: 80, down: 45)
        case .above: return .init(around: 0, down: 0)
        }
    }
}
