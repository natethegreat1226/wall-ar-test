import PhotosUI
import RealityKit
import SwiftUI

/// The whole screen: the camera, a crosshair, and the controls at the bottom.
struct ContentView: View {
    @StateObject private var session = PictureSession()
    @State private var chosenPhoto: PhotosPickerItem?
    @State private var showsAdjustments = false

    var body: some View {
        ZStack {
            CameraScreen(arView: session.arView)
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
        .padding(10)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }

    private var instruction: String {
        if session.cameraIsBlocked {
            return "Allow the camera in Settings, under Wall AR Test."
        }
        if let drift = session.lastDrift {
            return String(format: "%.1f cm away from the green dot", drift * 100)
        }
        if session.isSpotMarked {
            return "Move around, aim at the same detail again, then tap Check drift."
        }
        return session.mode == .wall ? wallInstruction : paperInstruction
    }

    private var wallInstruction: String {
        if session.isPlaced {
            return "Placed. To measure drift, aim at a small detail and tap Mark spot."
        }
        switch session.target {
        case .nothing: return "Aim at the wall and step slowly to the side."
        case .guessed: return "Wall guessed. Keep moving a little, or place it now."
        case .measured, .extended: return "Wall found. Tap Place here."
        }
    }

    private var paperInstruction: String {
        let look = session.pageLook
        if let page = look.page {
            if look.status == .holding {
                return "The page is covered. The picture stays where it was."
            }
            if look.isMeasured {
                return "On the page, \(session.pageSizeText(page))"
            }
            return "On the page. Move around it to measure its exact size "
                + "(\(min(look.viewCount, PageTracker.viewsNeeded)) of \(PageTracker.viewsNeeded) views)."
        }
        if session.target == .nothing {
            return "Aim at the table and move the phone slowly to the side."
        }
        return session.isFindingPage
            ? "Looking. Aim at the middle of the page, with all four corners in view."
            : "Table found. Aim at the page and tap Find page."
    }

    // MARK: - Bottom

    private var controls: some View {
        VStack(spacing: 10) {
            Picker("Surface", selection: $session.mode) {
                ForEach(PictureSession.Mode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)

            HStack {
                placeButton
                Button("Mark spot") { session.markSpot() }
                    .disabled(!session.isPlaced)
                Button("Check drift") { session.checkDrift() }
                    .disabled(!session.isSpotMarked)
            }
            .buttonStyle(.borderedProminent)

            if showsAdjustments { adjustments }
            if session.showsDeveloperView { DeveloperView(session: session) }

            HStack {
                PhotosPicker("Photo", selection: $chosenPhoto, matching: .images)
                Button("Grid") { session.use(.grid) }
                Button("Adjust") { showsAdjustments.toggle() }
                    .tint(showsAdjustments ? .green : nil)
                Button("Developer") { session.showsDeveloperView.toggle() }
                    .tint(session.showsDeveloperView ? .green : nil)
                Button("Restart") { session.startOver() }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(12)
        .background(.black.opacity(0.75))
    }

    @ViewBuilder
    private var placeButton: some View {
        if session.mode == .wall {
            Button(session.isPlaced ? "Move here" : "Place here") { session.placeOnWall() }
                .disabled(session.target == .nothing)
        } else if session.isFindingPage {
            Button("Stop") { session.stopFindingPage() }
        } else {
            Button(session.isPlaced ? "Find again" : "Find page") { session.findPage() }
        }
    }

    private var adjustments: some View {
        VStack(spacing: 6) {
            if session.mode == .wall {
                LabeledSlider(
                    label: "Width \(Int((session.wallWidth * 100).rounded())) cm",
                    value: $session.wallWidth,
                    range: 0.1...3
                )
            } else {
                LabeledSlider(
                    label: "Fill \(Int((session.paperFill * 100).rounded()))%",
                    value: $session.paperFill,
                    range: 0.2...1
                )
            }
            LabeledSlider(
                label: "Opacity \(Int((session.opacity * 100).rounded()))%",
                value: $session.opacity,
                range: 0.1...1
            )
            HStack {
                Toggle("Turn", isOn: $session.isTurned)
                if PictureSession.canShowPeopleInFront {
                    Toggle("Hand in front", isOn: $session.showsPeopleInFront)
                }
            }
            .toggleStyle(.button)
            .font(.subheadline)
        }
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
}

/// Puts the AR camera view inside SwiftUI.
private struct CameraScreen: UIViewRepresentable {
    let arView: ARView

    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

/// Thin lines, so a small detail stays visible underneath.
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
