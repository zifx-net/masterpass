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
    /// Converts to a bounded-size `OCRImageInput` so large camera scans never spike RAM
    /// (and never trigger `didReceiveMemoryWarningNotification` vault lock).
    func ocrImageInput(maxPixelSize: Int = OCREngine.maxPixelDimension) -> OCRImageInput? {
        guard let cgImage else { return nil }
        let maxSide = max(cgImage.width, cgImage.height)
        if maxSide <= maxPixelSize {
            return OCRImageInput(cgImage: cgImage, orientation: Self.cgOrientation(from: imageOrientation))
        }
        let ratio = CGFloat(maxPixelSize) / CGFloat(maxSide)
        let targetSize = CGSize(
            width: max(1, (size.width * scale * ratio).rounded()),
            height: max(1, (size.height * scale * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let resizedCG = resized.cgImage else { return nil }
        return OCRImageInput(cgImage: resizedCG, orientation: .up)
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
    /// Maximum pixel dimension for decoded OCR inputs: keeps Vision text sharp while capping
    /// per-image bitmap memory (~10-15 MB instead of ~180 MB for 48 MP HEIC photos).
    static let maxPixelDimension = 2560
    /// Preferred languages aligned with MasterPass's 5 localizations to improve short CJK lines.
    static let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]

    /// Decodes image data directly into a downsampled, EXIF-oriented `CGImage` without full-resolution allocation.
    static func decodeDownsampled(data: Data, maxPixelSize: Int = maxPixelDimension) -> OCRImageInput? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return OCRImageInput(cgImage: cgImage, orientation: .up)
    }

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
        request.recognitionLanguages = preferredLanguages
        request.usesLanguageCorrection = usesLanguageCorrection

        let handler = VNImageRequestHandler(cgImage: input.cgImage, orientation: input.orientation, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }
}
#endif
