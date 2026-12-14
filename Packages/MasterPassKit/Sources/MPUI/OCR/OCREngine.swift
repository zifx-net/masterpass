#if os(iOS)
import ImageIO
import UIKit
import Vision

/// In-memory image input for Vision OCR; never written to disk.
struct OCRImageInput: @unchecked Sendable {
    let cgImage: CGImage
    let orientation: CGImagePropertyOrientation
}

extension UIImage {
    func ocrImageInput() -> OCRImageInput? {
        guard let cgImage else { return nil }
        return OCRImageInput(cgImage: cgImage, orientation: Self.cgOrientation(from: imageOrientation))
    }

    private static func cgOrientation(from orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}

/// On-device Vision OCR engine (`VNRecognizeTextRequest`, accurate level, automatic language detection).
enum OCREngine {
    static func recognize(images: [OCRImageInput], usesLanguageCorrection: Bool) async throws -> String {
        guard !images.isEmpty else { return "" }
        return try await Task.detached(priority: .userInitiated) {
            var pageTexts: [String] = []
            pageTexts.reserveCapacity(images.count)
            for input in images {
                try Task.checkCancellation()
                let text = try recognizeSingle(input, usesLanguageCorrection: usesLanguageCorrection)
                if !text.isEmpty { pageTexts.append(text) }
            }
            return pageTexts.joined(separator: "\n")
        }.value
    }

    private static func recognizeSingle(_ input: OCRImageInput, usesLanguageCorrection: Bool) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = usesLanguageCorrection

        let handler = VNImageRequestHandler(cgImage: input.cgImage, orientation: input.orientation, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }
}
#endif
