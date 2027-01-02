import CoreGraphics
import Foundation
import ImageIO
import LettersKit
import Vision

/// Reads the words in a photo, on this device.
///
/// This happens before the agent starts. The person sees what was read and can correct it, no photo is kept, and the
/// dates are looked for in the words themselves.
enum LetterPhoto {
    /// Empty if there are no words in it, or if it isn't a picture.
    static func words(in photo: Data) async -> String {
        // Reading takes a second or two, which the screen shouldn't wait for.
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(photo as CFData, nil), let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return "" }
            // Photos are often stored on their side, with a note that says so.
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let turned = (properties?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            guard (try? VNImageRequestHandler(cgImage: picture, orientation: turned, options: [:]).perform([request])) != nil else { return "" }
            let seen = (request.results ?? []).compactMap { found -> SeenWords? in
                // Below this, Vision is guessing, such as in a pattern.
                guard let best = found.topCandidates(1).first, best.confidence >= 0.3 else { return nil }
                let box = found.boundingBox
                return SeenWords(text: best.string, left: box.minX, top: 1 - box.maxY, height: box.height)
            }
            return letterText(from: seen)
        }.value
    }

    /// The pages of one letter, in order.
    static func words(in pages: [Data]) async -> String {
        var texts: [String] = []
        for page in pages { texts.append(await words(in: page)) }
        return texts.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
