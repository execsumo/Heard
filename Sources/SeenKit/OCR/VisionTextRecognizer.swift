import CoreGraphics
import Foundation
import Vision

/// Vision-backed implementation of `TextRecognizing`.
///
/// Runs `VNRecognizeTextRequest` at the `.accurate` recognition level with
/// language correction enabled, then joins the recognized strings in natural
/// reading order (top-to-bottom, then left-to-right). Returns `nil` when the
/// image contains no recognizable text. Recognition quality is best on the
/// full-resolution image, so callers should OCR *before* any downscaling.
public final class VisionTextRecognizer: TextRecognizing {

    /// Creates a recognizer configured for accurate, language-corrected OCR.
    public init() {}

    /// Recognized text in natural reading order, or `nil` when the image
    /// contains no recognizable text. Runs on the full-resolution image.
    public func recognizeText(in image: CGImage) async throws -> String? {
        // Vision's `perform` is synchronous and can take seconds. Run it on a
        // background thread so the cooperative pool isn't pinned; everything
        // Vision-side is created inside the closure, so only the Sendable
        // CGImage crosses the boundary.
        let results: [VNRecognizedTextObservation]? = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[VNRecognizedTextObservation]?, Error>) in
            DispatchQueue.global().async {
                do {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.usesLanguageCorrection = true
                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    try handler.perform([request])
                    continuation.resume(returning: request.results)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        guard let observations = results, !observations.isEmpty else {
            return nil
        }

        let ordered = Self.readingOrder(of: observations.map(\.boundingBox)).map { observations[$0] }

        let lines = ordered.compactMap { observation -> String? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }

        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Indices of `boxes` in reading order: lines top-to-bottom, then left-to-right
    /// within a line. Boxes use Vision's coordinates (origin at the lower-left).
    /// A box joins the current line when its center is within half a text height of
    /// the line's first box, so closely spaced lines of small text stay separate.
    public static func readingOrder(of boxes: [CGRect]) -> [Int] {
        let topToBottom = boxes.indices.sorted { boxes[$0].midY > boxes[$1].midY }
        var lines: [[Int]] = []
        for index in topToBottom {
            if let first = lines.last?.first,
               boxes[first].midY - boxes[index].midY < min(boxes[first].height, boxes[index].height) / 2 {
                lines[lines.count - 1].append(index)
            } else {
                lines.append([index])
            }
        }
        return lines.flatMap { line in line.sorted { boxes[$0].minX < boxes[$1].minX } }
    }
}
