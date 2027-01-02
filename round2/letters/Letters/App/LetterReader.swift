import CoreGraphics
import Foundation
import PDFKit
import Vision

/// The words in a photo or a PDF, read on this phone. Empty when there are none or the file can't be read.
func words(in file: Data) async -> String {
    guard file.prefix(4) == Data("%PDF".utf8) else { return await recognized { try await $0.perform(on: file) } }
    guard let pdf = PDFDocument(data: file) else { return "" }
    var pages: [String] = []
    for index in 0 ..< pdf.pageCount {
        guard let page = pdf.page(at: index) else { continue }
        let text = page.string ?? ""
        if text.contains(where: \.isLetter) {
            pages.append(text)
        } else if let picture = picture(of: page) {
            // A scan that was saved as a PDF.
            pages.append(await recognized { try await $0.perform(on: picture) })
        }
    }
    return pages.joined(separator: "\n")
}

/// The words of several pages, in order.
func words(in files: [Data]) async -> String {
    var pages: [String] = []
    for file in files { pages.append(await words(in: file)) }
    return pages.filter { !$0.isEmpty }.joined(separator: "\n\n")
}

private func recognized(_ read: (RecognizeTextRequest) async throws -> [RecognizedTextObservation]) async -> String {
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    guard let lines = try? await read(request) else { return "" }
    return lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

private func picture(of page: PDFPage) -> CGImage? {
    let size = page.bounds(for: .mediaBox).size
    let image = page.thumbnail(of: CGSize(width: size.width * 3, height: size.height * 3), for: .mediaBox)
    #if os(macOS)
    return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    #else
    return image.cgImage
    #endif
}
