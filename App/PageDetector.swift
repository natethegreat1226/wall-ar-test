import CoreVideo
import Vision

/// Finds rough page corners anywhere in a camera picture with Apple's Vision
/// library. PageTracker then turns them into an exact page.
struct PageDetector {
    /// Returns possible pages, the most likely first. Each has four corners in
    /// pixels of the camera's own picture, which lies on its side.
    func findCorners(in picture: CVPixelBuffer) -> [[Pixel]] {
        let documents = VNDetectDocumentSegmentationRequest()

        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 3
        rectangles.minimumConfidence = 0.6
        rectangles.minimumSize = 0.2
        rectangles.minimumAspectRatio = 0.4
        rectangles.quadratureTolerance = 35

        // The app is used upright, so the camera's picture is turned to the right.
        let handler = VNImageRequestHandler(cvPixelBuffer: picture, orientation: .right)
        try? handler.perform([documents, rectangles])

        let found = (documents.results ?? []) + (rectangles.results ?? [])
        let width = Float(CVPixelBufferGetWidth(picture))
        let height = Float(CVPixelBufferGetHeight(picture))

        return found.map { observation in
            let corners = [
                observation.topLeft, observation.topRight,
                observation.bottomRight, observation.bottomLeft,
            ]
            // Vision counts from the lower left of the upright picture, from 0 to 1.
            return corners.map { corner in
                Pixel(
                    (1 - Float(corner.y)) * width,
                    (1 - Float(corner.x)) * height
                )
            }
        }
    }
}
