import AVFoundation

/// Writes camera pictures to a video file. Only the camera is recorded, not the
/// picture that the app shows on top.
actor VideoRecorder {
    enum Kind {
        /// Three pictures a second, played 10 times as fast.
        case timeLapse
        /// A short clip at normal speed, to study a problem later.
        case testClip

        /// Seconds between two pictures.
        var interval: TimeInterval {
            switch self {
            case .timeLapse: return 1 / 3
            case .testClip: return 1 / 16
            }
        }

        /// Bits per second. A whole test clip stays under 25 MB.
        fileprivate var bitRate: Int {
            switch self {
            case .timeLapse: return 8_000_000
            case .testClip: return 6_000_000
            }
        }

        fileprivate var fileName: String {
            switch self {
            case .timeLapse: return "time-lapse"
            case .testClip: return "test-clip"
            }
        }
    }

    enum Answer {
        case added, skipped, failed
    }

    let url: URL
    private let kind: Kind
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var pictureCount: Int64 = 0
    private var firstTime: TimeInterval?

    init(_ kind: Kind) {
        self.kind = kind
        let folder = FileManager.default.temporaryDirectory
        url = folder.appendingPathComponent("\(kind.fileName)-\(UUID().uuidString.prefix(8)).mp4")
    }

    /// Adds a picture that was taken at `time`, in seconds. The first one also
    /// decides the size of the video.
    func add(_ picture: CVPixelBuffer, at time: TimeInterval) -> Answer {
        if writer == nil {
            guard begin(with: picture) else { return .failed }
            firstTime = time
        }
        guard let input, let adaptor, let firstTime, writer?.status == .writing else { return .failed }
        guard input.isReadyForMoreMediaData else { return .skipped }

        let videoTime: CMTime
        switch kind {
        case .timeLapse: videoTime = CMTime(value: pictureCount, timescale: 30)
        case .testClip: videoTime = CMTime(seconds: time - firstTime, preferredTimescale: 600)
        }
        pictureCount += 1
        return adaptor.append(picture, withPresentationTime: videoTime) ? .added : .failed
    }

    /// Ends the video. Returns nil if there is nothing to show.
    func finish() async -> URL? {
        guard let writer, writer.status == .writing, pictureCount > 0 else { return nil }
        input?.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed ? url : nil
    }

    private func begin(with picture: CVPixelBuffer) -> Bool {
        guard let writer = try? AVAssetWriter(url: url, fileType: .mp4) else { return false }

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: CVPixelBufferGetWidth(picture),
            AVVideoHeightKey: CVPixelBufferGetHeight(picture),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: kind.bitRate],
        ])
        input.expectsMediaDataInRealTime = true
        // The camera's pictures lie on their side when the phone is upright.
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        guard writer.canAdd(input) else { return false }
        writer.add(input)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        return true
    }
}
