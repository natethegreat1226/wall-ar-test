import AVFoundation

/// Makes a short video of a long drawing: one camera picture a second, played
/// 30 times as fast. Only the camera is recorded, not the picture on top.
actor TimeLapse {
    /// Seconds between two pictures.
    static let interval: TimeInterval = 1
    private static let picturesPerSecond: Int32 = 30

    private let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var pictureCount: Int64 = 0

    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("time-lapse-\(UUID().uuidString).mp4")
    }

    /// Adds a picture. The first one also decides the size of the video.
    /// Returns false if recording doesn't work.
    func add(_ picture: CVPixelBuffer) -> Bool {
        if writer == nil {
            guard begin(with: picture) else { return false }
        }
        guard let input, let adaptor, writer?.status == .writing else { return false }
        guard input.isReadyForMoreMediaData else { return true } // Skip this one.

        let time = CMTime(value: pictureCount, timescale: Self.picturesPerSecond)
        pictureCount += 1
        return adaptor.append(picture, withPresentationTime: time)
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
