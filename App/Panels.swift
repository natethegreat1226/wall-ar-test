import SwiftUI

/// Round buttons at the right edge for what is needed while drawing.
struct SideButtons: View {
    @ObservedObject var session: PictureSession

    var body: some View {
        VStack(spacing: 14) {
            button("Hide picture", isOn: $session.isHidden, on: "eye.slash.fill", off: "eye.fill")
            button("Blink picture", isOn: $session.isBlinking, on: "circle.righthalf.filled", off: "circle.lefthalf.filled")
            button("Lock picture", isOn: $session.isLocked, on: "lock.fill", off: "lock.open.fill")
            button("Light", isOn: $session.lightIsOn, on: "bolt.fill", off: "bolt.slash.fill")
            button("Record time-lapse", isOn: isRecording, on: "stop.circle.fill", off: "record.circle")
        }
    }

    private var isRecording: Binding<Bool> {
        Binding(
            get: { session.recording == .timeLapse },
            set: { _ in session.toggleRecording(.timeLapse) }
        )
    }

    private func button(_ name: String, isOn: Binding<Bool>, on: String, off: String) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Image(systemName: isOn.wrappedValue ? on : off)
                .font(.system(size: 17))
                .foregroundStyle(isOn.wrappedValue ? .yellow : .white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.55), in: Circle())
        }
        .accessibilityLabel(name)
        .accessibilityValue(isOn.wrappedValue ? "On" : "Off")
    }
}

/// Turns the picture into something that's easy to trace.
struct StylePanel: View {
    @ObservedObject var session: PictureSession

    private struct Ink {
        let name: String
        let color: SIMD3<UInt8>
    }

    private let inks = [
        Ink(name: "Magenta", color: SIMD3(200, 30, 180)),
        Ink(name: "Red", color: SIMD3(225, 30, 30)),
        Ink(name: "Blue", color: SIMD3(20, 90, 230)),
        Ink(name: "Green", color: SIMD3(0, 150, 60)),
        Ink(name: "Black", color: SIMD3(0, 0, 0)),
        Ink(name: "White", color: SIMD3(255, 255, 255)),
    ]

    private var hasLines: Bool {
        session.filter.style == .drawing || session.filter.style == .outline
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("Style", selection: $session.filter.style) {
                ForEach(PictureFilter.Style.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)

            if hasLines {
                LabeledSlider(
                    label: "Detail \(Int(session.filter.detail))",
                    value: $session.filter.detail,
                    range: 1...100
                )
                HStack {
                    Stepper("Thickness \(session.filter.thickness)", value: $session.filter.thickness, in: 1...8)
                        .font(.subheadline)
                        .fixedSize()
                    Spacer()
                    inkButtons
                }
            }
            if session.filter.style == .tones {
                Stepper("\(session.filter.toneCount) tones", value: $session.filter.toneCount, in: 2...8)
                    .font(.subheadline)
            }
            HStack {
                Toggle("Remove background", isOn: $session.filter.removesBackground)
                    .toggleStyle(.button)
                    .font(.subheadline)
                Spacer()
                if session.isPreparingPicture {
                    ProgressView()
                }
            }
        }
    }

    private var inkButtons: some View {
        HStack(spacing: 6) {
            ForEach(inks, id: \.name) { ink in
                Button {
                    session.filter.inkColor = ink.color
                } label: {
                    Circle()
                        .fill(Color(
                            red: Double(ink.color.x) / 255,
                            green: Double(ink.color.y) / 255,
                            blue: Double(ink.color.z) / 255
                        ))
                        .stroke(session.filter.inkColor == ink.color ? .yellow : .gray, lineWidth: 2)
                        .frame(width: 24, height: 24)
                }
                .accessibilityLabel(ink.name)
            }
        }
    }
}

/// Size, opacity, the hand mask, and saving a wall.
struct AdjustPanel: View {
    @ObservedObject var session: PictureSession
    @State private var isAskingToReplace = false

    var body: some View {
        VStack(spacing: 8) {
            if session.mode == .wall {
                LabeledSlider(
                    label: "Width \(Int((session.layout.width * 100).rounded())) cm",
                    value: $session.layout.width,
                    range: 0.1...3
                )
            } else {
                LabeledSlider(
                    label: "Fill \(Int((session.layout.fill * 100).rounded()))%",
                    value: $session.layout.fill,
                    range: 0.2...1.5
                )
            }
            LabeledSlider(
                label: "Opacity \(Int((session.opacity * 100).rounded()))%",
                value: $session.opacity,
                range: 0.1...1
            )
            HStack {
                Text("Hand mask").font(.subheadline)
                Picker("Hand mask", selection: handMethod) {
                    ForEach(PictureSession.availableHandMethods, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            HStack {
                Button("Fit to page", systemImage: "arrow.up.left.and.arrow.down.right") {
                    session.fitToPage()
                }
                Button("Start over", role: .destructive) { session.startOver() }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
            HStack {
                Button("Turn") { session.layout.quarterTurn() }
                Button("Center") { session.layout.center() }
                NudgeButtons(layout: $session.layout)
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
            if session.mode == .wall {
                wallButtons
            }
        }
        .disabled(session.isLocked)
    }

    /// Only one wall is kept, so a new one replaces it.
    private var wallButtons: some View {
        HStack {
            Button {
                if session.wallSavedAt == nil {
                    session.saveWall()
                } else {
                    isAskingToReplace = true
                }
            } label: {
                if session.isSavingWall {
                    HStack { ProgressView(); Text("Saving") }
                } else {
                    Text("Save wall")
                }
            }
            .disabled(!session.isPlaced || session.isSavingWall)

            Button("Open wall") { session.openSavedWall() }
                .disabled(session.wallSavedAt == nil || session.isSavingWall)

            Text(session.wallSavedAt.map {
                "Saved \($0.formatted(date: .abbreviated, time: .shortened))"
            } ?? "None saved yet")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.bordered)
        .font(.subheadline)
        .confirmationDialog(
            "Replace the saved wall?", isPresented: $isAskingToReplace, titleVisibility: .visible
        ) {
            Button("Replace") { session.saveWall() }
        } message: {
            Text("The app keeps one wall. The one you saved before will be gone.")
        }
    }

    private var handMethod: Binding<PictureSession.HandMethod> {
        Binding(
            get: { session.handMethod },
            set: { session.handMethods[session.mode] = $0 }
        )
    }
}

/// Moves the picture by exactly one millimetre at a time.
private struct NudgeButtons: View {
    @Binding var layout: PictureLayout
    private let step: Float = 0.001

    var body: some View {
        HStack(spacing: 4) {
            arrow("arrow.left", name: "1 mm left") { layout.right -= step }
            arrow("arrow.right", name: "1 mm right") { layout.right += step }
            arrow("arrow.up", name: "1 mm up") { layout.up += step }
            arrow("arrow.down", name: "1 mm down") { layout.up -= step }
        }
        .buttonRepeatBehavior(.enabled)
    }

    private func arrow(_ symbol: String, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .accessibilityLabel(name)
    }
}

struct LabeledSlider: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .monospacedDigit()
                .frame(width: 120, alignment: .leading)
            Slider(value: $value, in: range)
        }
    }
}
