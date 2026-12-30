import PhotosUI
import SwiftUI

/// The whole screen: the camera, a crosshair, and the controls at the bottom.
struct ContentView: View {
    /// The panels that can be opened above the bottom row, one at a time.
    enum Panel {
        case adjust, position, developer
    }

    /// The version for the App Store is built with STORE and has no Developer tab.
    #if STORE
    static let hasDeveloperTab = false
    #else
    static let hasDeveloperTab = true
    #endif

    @StateObject private var session = PictureSession()
    @State private var chosenPhoto: PhotosPickerItem?
    @State private var isChoosingPhoto = false
    @State private var openPanel: Panel?
    @State private var showsGuide: Bool
    @Environment(\.scenePhase) private var scenePhase

    /// The screen tests open a panel right away.
    init(openPanel: Panel? = nil, showsGuide: Bool = FirstStartGuide.isWanted) {
        _openPanel = State(initialValue: openPanel)
        _showsGuide = State(initialValue: showsGuide)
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
                    if session.isScanning, openPanel != nil {
                        SmallScanGuide(model: session.scanModel) { openPanel = nil }
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                    Spacer()
                    SideButtons(session: session)
                }
                .padding(.top, 8)
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity)
                controls
            }
            .accessibilityHidden(showsGuide)

            if showsGuide {
                FirstStartGuide { mode in
                    FirstStartGuide.markAsSeen()
                    showsGuide = false
                    session.start()
                    session.mode = mode
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear {
            // The guide comes before the question about the camera.
            if !showsGuide { session.start() }
        }
        .photosPicker(isPresented: $isChoosingPhoto, selection: $chosenPhoto, matching: .images)
        .onChange(of: chosenPhoto) { _, photo in
            Task { await load(photo) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.appWasLeft() }
            if phase == .active { session.appCameBack() }
        }
        .onChange(of: openPanel, initial: true) { _, panel in
            session.showsDeveloperMarks = panel == .developer
        }
    }

    // MARK: - Top

    private var statusBar: some View {
        CalmMessage(message: message) { message in
            VStack(spacing: 4) {
                Text(message.title)
                    .font(.headline)
                Text(message.text)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
            }
            .padding(10)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
        }
    }

    private var message: Message {
        let situation = [
            session.mode.rawValue, session.notice ?? "",
            session.lastDrift.map { "\($0)" } ?? "",
            "\(session.isPlaced) \(session.isFindingPage) \(session.isOpeningWall)",
            "\(session.isSpotMarked) \(session.isLocked) \(session.cameraIsBlocked) \(session.zoom.isOn)",
            "\(session.isScanning) \(session.pageLook.scan.doneZones.count)",
        ].joined(separator: "|")
        return Message(title: title, text: session.notice ?? instruction, situation: situation)
    }

    private var title: String {
        if session.cameraIsBlocked { return "Camera is blocked" }
        if session.isScanning, session.trackingStatus == "Good" { return scanTitle }
        return session.trackingStatus
    }

    private var scanTitle: String {
        let scan = session.pageLook.scan
        guard let zone = scan.wantedZone else { return "Page found" }
        if scan.isAtOpenZone {
            return "Hold still"
        }
        switch zone {
        case .front: return "Move to the front"
        case .left: return "Move to the left side"
        case .right: return "Move to the right side"
        case .above: return "Hold the phone above the page"
        }
    }

    private var instruction: String {
        if session.cameraIsBlocked {
            return "Allow the camera in Settings, under AR Vision."
        }
        if session.isOpeningWall {
            return "Looking for your saved surface. Stand where you stood before and move the phone slowly."
        }
        if session.cannotFindRoom {
            return "Can't find the surface again. Aim at it from where you stood, or tap Start over under Position."
        }
        if session.trackingStatus == "Too few details" {
            return "The surface is too plain. Put up a few strips of tape or make some pencil marks."
        }
        if let tip = session.tip {
            return tip
        }
        if let drift = session.lastDrift {
            return String(format: "%.1f cm away from the green dot. Realign moves the picture back.", drift * 100)
        }
        if session.isSpotMarked {
            return "Move around, aim at the same detail again, then tap Check."
        }
        return session.mode == .surface ? surfaceInstruction : paperInstruction
    }

    private var surfaceInstruction: String {
        if session.isPlaced {
            if session.isOnTable {
                return "Drawing on paper? Tap Fit to page, then the picture follows the sheet."
            }
            if session.zoom.isOn {
                return "Enlarged. Drag to look around, pinch to zoom."
            }
            return session.isLocked
                ? "Locked. Your fingers won't move the picture."
                : "Drag, pinch and turn the picture with your fingers."
        }
        switch session.target {
        case .nothing: return "Aim at a wall or table and move slowly to the side. For a sheet of paper, tap Position."
        case .guessed: return "Surface guessed. Keep moving a little, or place it now."
        case .measured, .extended: return "Surface found. For a sheet of paper, choose Paper under Position."
        }
    }

    private var paperInstruction: String {
        let look = session.pageLook
        if let page = look.page {
            if look.status == .holding {
                return look.handShare > 0.02
                    ? "The page is covered. The picture stays where it was."
                    : "Lay the paper flat and keep it in view. The picture finds it again."
            }
            if session.isScanning {
                return look.scan.isAtOpenZone
                    ? "Keep the whole page in view."
                    : "Keep the whole page in view while you move."
            }
            if session.zoom.isOn {
                return "Enlarged. Drag to look around. To move the picture, go back to 1."
            }
            if look.isMeasured {
                return "On the page, \(session.pageSizeText(page))"
            }
            return "On the page. Its size is a guess. Move around it to measure it."
        }
        if session.target == .nothing, !session.isFindingPage {
            return "Aim at the table and move the phone slowly to the side."
        }
        return session.isFindingPage
            ? "Looking. Aim at the middle of the page, with all four corners in view."
            : "Table found. Aim at the page and tap Find page."
    }

    // MARK: - Bottom

    /// From top to bottom: an open panel, the one main button, and the tab bar.
    private var controls: some View {
        VStack(spacing: 12) {
            if !session.finishedRecordings.isEmpty {
                finishedRecordingRow
            }

            switch openPanel {
            case .adjust: AdjustPanel(session: session)
            case .position: PositionPanel(session: session) { showsGuide = true }
            case .developer: DeveloperView(session: session)
            case nil where session.isScanning:
                ScanGuide(model: session.scanModel) { session.skipScan() }
            case nil: zoomRow
            }

            HStack(spacing: 8) {
                mainButton
                if session.isOnTable, !session.isLocked {
                    mainButton("Fit to page", symbol: "doc.viewfinder", isBright: true) {
                        session.fitToPage()
                    }
                }
            }
            tabBar
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .fixedSize(horizontal: false, vertical: true) // The panels get the height they need.
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(.black.opacity(0.75))
    }

    /// Like the zoom buttons in Apple's camera. All but the 0.5 lens only enlarge
    /// the view, see ViewZoom.
    private var zoomRow: some View {
        HStack(spacing: 10) {
            if PictureSession.hasWideLens {
                zoomButton("0.5", name: "0.5 lens", isOn: session.usesWideLens) {
                    session.usesWideLens.toggle()
                }
            }
            ForEach([1, 2, 3], id: \.self) { step in
                let isOn = Int(session.zoom.scale + 0.01).clamped(to: 1...3) == step
                zoomButton(
                    isOn ? "\(scaleText)×" : "\(step)", name: "Enlarge \(step) times", isOn: isOn
                ) { session.setZoom(CGFloat(step)) }
            }
        }
    }

    private var scaleText: String {
        let scale = Double(session.zoom.scale)
        return abs(scale - scale.rounded()) < 0.05 ? String(Int(scale.rounded())) : String(format: "%.1f", scale)
    }

    private func zoomButton(_ title: String, name: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn ? .yellow : .white)
                .frame(width: isOn ? 40 : 34, height: isOn ? 40 : 34)
                .background(.white.opacity(0.15), in: Circle())
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Bright while there is something to place. Once the picture is there it
    /// steps back, but stays in the same spot to place it again.
    @ViewBuilder
    private var mainButton: some View {
        if session.isOpeningWall {
            mainButton("Cancel", symbol: "xmark", isBright: false) { session.cancelOpening() }
        } else if session.isFindingPage {
            mainButton("Stop looking", symbol: "xmark", isBright: false) { session.stopFindingPage() }
        } else if session.mode == .surface {
            mainButton(
                session.isPlaced ? "Move picture here" : "Place picture here",
                symbol: session.isPlaced ? "arrow.up.and.down.and.arrow.left.and.right" : "plus.viewfinder",
                isBright: !session.isPlaced
            ) { session.placeOnWall() }
                .disabled(session.target == .nothing || session.isLocked)
        } else {
            mainButton(
                session.isPlaced ? "Find page again" : "Find page",
                symbol: session.isPlaced ? "arrow.clockwise" : "doc.viewfinder",
                isBright: !session.isPlaced
            ) { session.findPage() }
                .disabled(session.isLocked)
        }
    }

    private func mainButton(
        _ title: String,
        symbol: String,
        isBright: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(MainButtonStyle(isBright: isBright, height: openPanel == .developer ? 42 : 50))
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            photoTab
            tab("Grid", symbol: "grid", isOn: session.showsGrid && session.hasPhoto) {
                session.showsGrid.toggle()
            }
            .disabled(!session.hasPhoto) // Without a photo, the test grid shows already.
            panelTab("Adjust", symbol: "slider.horizontal.3", opens: .adjust)
            panelTab("Position", symbol: "move.3d", opens: .position)
            if Self.hasDeveloperTab {
                panelTab("Developer", symbol: "wrench.and.screwdriver", opens: .developer)
            }
        }
    }

    @ViewBuilder
    private var photoTab: some View {
        if session.hasPhoto {
            Menu {
                Button("Choose another photo", systemImage: "photo") { isChoosingPhoto = true }
                Button("Back to the test grid", systemImage: "grid") { session.use(.grid) }
            } label: {
                TabLabel(title: "Photo", symbol: "photo", isOn: false)
            }
        } else {
            tab("Photo", symbol: "photo", isOn: false) { isChoosingPhoto = true }
        }
    }

    private func panelTab(_ title: String, symbol: String, opens panel: Panel) -> some View {
        tab(title, symbol: symbol, isOn: openPanel == panel) {
            openPanel = openPanel == panel ? nil : panel
        }
    }

    private func tab(
        _ title: String,
        symbol: String,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            TabLabel(title: title, symbol: symbol, isOn: isOn)
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private var finishedRecordingRow: some View {
        let finished = session.finishedRecordings
        if let kind = finished.first?.kind {
            HStack {
                ShareLink(items: finished.map(\.file)) {
                    Label(
                        kind == .timeLapse ? "Save or share the time-lapse"
                            : finished.count > 1 ? "Share the test clip, \(finished.count) parts" : "Share the test clip",
                        systemImage: "square.and.arrow.up"
                    )
                }
                Button("Delete", role: .destructive) { session.discardRecording() }
            }
            .buttonStyle(.bordered)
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

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(range.upperBound, Swift.max(range.lowerBound, self)) }
}

/// The one large button.
struct MainButtonStyle: ButtonStyle {
    let isBright: Bool
    let height: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isBright ? .black : .white)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(isBright ? Color.white : Color.white.opacity(0.18), in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
    }
}

/// A symbol with its name below, without a frame, so it doesn't look like the
/// main button.
private struct TabLabel: View {
    let title: String
    let symbol: String
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .frame(height: 24)
            Text(title).font(.system(size: 11))
        }
        .foregroundStyle(isOn ? .yellow : .white)
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.35)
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
