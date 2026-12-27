import UIKit

/// Short vibrations, so that something can be noticed without reading.
@MainActor
enum Feedback {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func problem() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func tap() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
}
