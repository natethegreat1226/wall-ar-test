import PhotosUI
import RealityKit
import SwiftUI

/// The whole screen: the camera, a crosshair, and the controls at the bottom.
struct ContentView: View {
    @StateObject private var session = WallSession()
    @State private var chosenPhoto: PhotosPickerItem?
    @State private var reportWasCopied = false

    var body: some View {
        ZStack {
            CameraView(arView: session.arView)
                .ignoresSafeArea()

            Crosshair(isOnSurface: session.isPlaced || session.target != .nothing)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                statusBar
                Spacer()
                controls
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear { session.start() }
        .onChange(of: chosenPhoto) { _, photo in
            Task { await load(photo) }
        }
    }

    // MARK: - Top

    private var statusBar: some View {
        VStack(spacing: 4) {
            Text(session.cameraIsBlocked ? "Camera is blocked" : session.trackingStatus)
                .font(.headline)
            Text(instruction)
                .font(.subheadline)
                .multilineTextAlignment(.center)
        }
        .padding(12)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
        .padding()
    }

    private var instruction: String {
        if session.cameraIsBlocked {
            return "Allow the camera in Settings, under Wall AR Test."
        }
        if let drift = session.lastDrift {
            return String(format: "%.1f cm away from the green dot", drift * 100)
        }
        if session.isSpotMarked {
            return "Walk around, aim at the same detail again, then tap Check drift."
        }
        if session.isPlaced {
            return "Aim at a small detail on the wall, such as a switch corner, then tap Mark spot."
        }
        switch session.target {
        case .nothing:
            return "Aim at the wall and step slowly to the side."
        case .guessed:
            return "Wall guessed. Keep moving a little, or place it now."
        case .measured, .extended:
            return "Wall found. Tap Place here."
        }
    }

    // MARK: - Bottom

    private var controls: some View {
        VStack(spacing: 12) {
            HStack {
                Button(session.isPlaced ? "Move here" : "Place here") {
                    session.placePicture()
                }
                .disabled(session.target == .nothing)

                Button("Mark spot") { session.markSpot() }
                    .disabled(!session.isPlaced)

                Button("Check drift") { session.checkDrift() }
                    .disabled(!session.isSpotMarked)
            }
            .buttonStyle(.borderedProminent)

            LabeledSlider(
                label: "Width \(Int((session.width * 100).rounded())) cm",
                value: $session.width,
                range: 0.1...3
            )
            LabeledSlider(
                label: "Opacity \(Int((session.opacity * 100).rounded()))%",
                value: $session.opacity,
                range: 0.1...1
            )
            if WallSession.canShowPeopleInFront {
                Toggle("Show my hand in front", isOn: $session.showsPeopleInFront)
                    .font(.subheadline)
            }

            HStack {
                PhotosPicker("Photo", selection: $chosenPhoto, matching: .images)
                Button("Grid") { session.use(.grid) }
                Button("Start over") { session.startOver() }
                Button(reportWasCopied ? "Copied" : "Copy report") { copyReport() }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding()
        .background(.black.opacity(0.75))
    }

    // MARK: - Actions

    private func load(_ photo: PhotosPickerItem?) async {
        guard let photo else { return }

        if let data = try? await photo.loadTransferable(type: Data.self),
           let picture = TestPicture.photo(from: data) {
            session.use(picture)
        }
        chosenPhoto = nil // Lets the same photo be picked again.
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

/// Puts the AR camera view inside SwiftUI.
private struct CameraView: UIViewRepresentable {
    let arView: ARView

    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

/// Thin lines, so a small detail on the wall stays visible underneath.
private struct Crosshair: View {
    let isOnSurface: Bool

    var body: some View {
        ZStack {
            Rectangle().frame(width: 1, height: 40)
            Rectangle().frame(width: 40, height: 1)
        }
        .foregroundStyle(isOnSurface ? .green : .white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

private struct LabeledSlider: View {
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
