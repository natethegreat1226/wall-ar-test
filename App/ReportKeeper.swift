import Foundation

/// Keeps the test reports on the phone, so that closing the app or tapping
/// Start over doesn't lose them. The latest few are kept.
final class ReportKeeper {
    struct Saved: Equatable {
        var file: URL
        var startedAt: Date
    }

    static let mostReports = 5
    /// Seconds between two saves of a running report.
    static let interval = 10.0
    /// Shorter tests aren't worth keeping.
    static let shortest = 20.0

    private let folder: URL
    private let writing = DispatchQueue(label: "reports", qos: .utility)
    private var current: Date?
    private var savedLength = 0.0

    /// The app's own folder, unless a test gives another one.
    init(folder: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Reports", isDirectory: true)) {
        self.folder = folder
    }

    /// Reports of tests that are over, the newest first.
    var earlier: [Saved] {
        Self.reports(in: folder).filter { $0.startedAt != current.map(Self.rounded) }
    }

    /// Saves the report in the background, if it's time for that. The last one
    /// of a test is saved right away.
    func keep(startedAt: Date, length: TimeInterval, isLast: Bool, data: @escaping @Sendable () -> Data?) {
        if startedAt != current {
            current = startedAt
            savedLength = 0
        }
        guard length >= Self.shortest, isLast || length >= savedLength + Self.interval else { return }
        savedLength = length

        let folder = folder
        let file = folder.appendingPathComponent(
            "ar-vision-report-\(Int(Self.rounded(startedAt).timeIntervalSince1970)).json"
        )
        let work = { @Sendable in
            guard let data = data() else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            for old in Self.reports(in: folder).dropFirst(Self.mostReports) {
                try? FileManager.default.removeItem(at: old.file)
            }
        }
        if isLast {
            writing.sync(execute: work)
        } else {
            writing.async(execute: work)
        }
    }

    private static func rounded(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private static func reports(in folder: URL) -> [Saved] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            let name = file.deletingPathExtension().lastPathComponent
            guard let seconds = name.split(separator: "-").last.flatMap({ Double($0) }) else { return nil }
            return Saved(file: file, startedAt: Date(timeIntervalSince1970: seconds))
        }.sorted { $0.startedAt > $1.startedAt }
    }
}
