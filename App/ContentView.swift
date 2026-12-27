import PhotosUI
import SwiftUI

/// The whole screen: the camera, a crosshair, and the controls at the bottom.
struct ContentView: View {
    /// The panels that can be opened above the bottom row, one at a time.
    enum Panel {
        case style, adjust, developer
    }

    @StateObject private var session = PictureSession()
    @State private var chosenPhoto: PhotosPickerItem?
    @State private var openPanel: Panel?
    @Environment(\.scenePhase) private var scenePhase

    /// The screen tests open a panel right away.
    init(openPanel: Panel? = nil) {
        _openPanel = State(initialValue: openPanel)
    }

    var body: some View {
        ZStack {
            CameraScreen(view: session.cameraView)
                .ignoresSafeArea()

            Crosshair(isOnSurface: session.isPlaced || session.target != .nothing)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                statusBar
                HStack {
                    Spacer()
                    SideButtons(session: session)
                }
                .padding(.trailing, 8)
                .frame(maxHeight: .infinity)
                controls
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear { session.start() }
        .onChange(of: chosenPhoto) { _, photo in
            Task { await load(photo) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.stopRecording() }
        }
        .onChange(of: openPanel, initial: true) { _, panel in
            session.showsDeveloperMarks = panel == .developer
        }
    }

    // MARK: - Top

    private var statusBar: some View {
        VStack(spacing: 4) {
            Text(session.cameraIsBlocked ? "Camera is blocked" : session.trackingStatus)
                .font(.headline)
            Text(session.notice ?? instruction)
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
        if session.isOpeningWall {
            return "Stand where you stood before and point the phone at the same wall."
        }
        if session.trackingStatus == "Too few details" {
            return "The wall is too plain. Put up a few strips of tape or make some pencil marks."
        }
        if let tip = session.tip {
            return tip
        }
        if let drift = session.lastDrift {
            return String(format: "%.1f cm away from the green dot. Realign moves the picture back.", drift * 100)
        }
        if session.isSpotMarked {
            return "Move around, aim at the same detail again, then tap Check drift."
        }
        return session.mode == .wall ? wallInstruction : paperInstruction
    }

    private var wallInstruction: String {
        if session.isPlaced {
            return session.isLocked
                ? "Locked. Your fingers won't move the picture."
                : "Drag, pinch and turn the picture with your fingers."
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
                if session.isSpotMarked {
                    Button("Check drift") { session.checkDrift() }
                    Button("Realign") { session.realign() }
                } else {
                    Button("Mark spot") { session.markSpot() }
                        .disabled(!session.isPlaced)
                }
            }
            .buttonStyle(.borderedProminent)

            if let video = session.finishedVideo {
                HStack {
                    ShareLink("Save or share the time-lapse", item: video)
                    Button("Close") { session.finishedVideo = nil }
                }
                .buttonStyle(.bordered)
                .font(.subheadline)
            }

            switch openPanel {
            case .style: StylePanel(session: session)
            case .adjust: AdjustPanel(session: session)
            case .developer: DeveloperView(session: session)
            case nil: EmptyView()
            }

            HStack {
                PhotosPicker("Photo", selection: $chosenPhoto, matching: .images)
                Button("Grid") { session.use(.grid) }
                panelButton("Style", opens: .style)
                panelButton("Adjust", opens: .adjust)
                panelButton("Developer", opens: .developer)
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .fixedSize(horizontal: false, vertical: true) // The panels get the height they need.
        .padding(12)
        .background(.black.opacity(0.75))
    }

    @ViewBuilder
    private var placeButton: some View {
        if session.isOpeningWall {
            Button("Cancel") { session.cancelOpening() }
        } else if session.mode == .wall {
            Button(session.isPlaced ? "Move here" : "Place here") { session.placeOnWall() }
                .disabled(session.target == .nothing || session.isLocked)
        } else if session.isFindingPage {
            Button("Stop") { session.stopFindingPage() }
        } else {
            Button(session.isPlaced ? "Find again" : "Find page") { session.findPage() }
                .disabled(session.isLocked)
        }
    }

    private func panelButton(_ title: String, opens panel: Panel) -> some View {
        Button(title) {
            openPanel = openPanel == panel ? nil : panel
        }
        .tint(openPanel == panel ? .green : nil)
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
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ view: UIView, context: Context) {}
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
