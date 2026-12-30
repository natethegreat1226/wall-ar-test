import SwiftUI

/// Shown on the first start, before the camera is asked for, and again from the
/// question mark under Position.
struct FirstStartGuide: View {
    /// Called with what the picture goes on.
    let choose: (PictureSession.Mode) -> Void

    private static let key = "hasSeenGuide"

    static var isWanted: Bool { !UserDefaults.standard.bool(forKey: key) }
    static func markAsSeen() { UserDefaults.standard.set(true, forKey: key) }

    var body: some View {
        VStack(spacing: 24) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text("Trace any picture")
                        .font(.largeTitle.bold())
                        .padding(.top, 32)
                    step("iphone", "Put the phone on a stand",
                         "It should look down at your paper from the front, 30 to 60 cm away.")
                    step("photo", "Choose a picture",
                         "Tap Photo. Your pictures stay on your phone.")
                    step("doc.viewfinder", "Let it find your surface",
                         "Aim at the paper and tap Find page. On a wall, tap Place picture here.")
                    step("pencil.and.outline", "Draw while you watch the screen",
                         "The picture stays in place, even when the paper moves.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 12) {
                Text("What do you want to draw on?")
                    .font(.headline)
                button("Paper", symbol: "doc", mode: .paper, isBright: true)
                button("Wall or other surface", symbol: "square.dashed", mode: .surface, isBright: false)
                Text("Next, the app asks to use the camera.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }

    private func step(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.yellow)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func button(
        _ title: String, symbol: String, mode: PictureSession.Mode, isBright: Bool
    ) -> some View {
        Button { choose(mode) } label: {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(MainButtonStyle(isBright: isBright, height: 50))
    }
}
