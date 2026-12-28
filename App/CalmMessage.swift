import SwiftUI

/// What the bar at the top says.
struct Message: Equatable {
    var title: String
    var text: String
    /// What the app is doing. When this changes, the person has done something
    /// or a step is finished, so the new text shows at once.
    var situation: String
}

/// Shows a message long enough to read it. Within the same situation a text
/// stays for a while, and a new one has to last before it's shown.
struct CalmMessage<Content: View>: View {
    let message: Message
    private let content: (Message) -> Content

    @State private var shown: Message?
    @State private var shownSince = Date.distantPast

    /// In seconds.
    private let shortestStay = 2.5
    private let settling = 0.7

    init(message: Message, @ViewBuilder content: @escaping (Message) -> Content) {
        self.message = message
        self.content = content
    }

    var body: some View {
        content(shown?.situation == message.situation ? shown ?? message : message)
            // A task is cancelled when the message changes, so a text that was
            // only there for a moment never shows.
            .task(id: message) {
                if let shown, shown.situation == message.situation {
                    guard shown != message else { return }
                    let rest = shortestStay - Date().timeIntervalSince(shownSince)
                    try? await Task.sleep(for: .seconds(max(settling, rest)))
                    guard !Task.isCancelled else { return }
                }
                shown = message
                shownSince = Date()
            }
    }
}
