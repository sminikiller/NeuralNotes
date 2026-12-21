import UIKit
import CoreGraphics
import ImageIO
import NeuralNotesCore

/// Immutable source PDFs are shared by paper rendering; images are bounded by cost.
@MainActor
final class DocumentRenderCache {
    static let shared = DocumentRenderCache()
    private let pdfs = NSCache<NSURL, PDFBox>()
    private let images = NSCache<NSURL, UIImage>()
    private let crops = NSCache<NSString, UIImage>()
    private weak var latestSnippet: UIImage?

    // The encoder already has the upright bitmap. Keep it in the existing
    // cost-limited cache so the first frame need not decode the new PNG again.
    func primeSnippet(_ bitmap: CGImage, at url: URL) {
        let image = UIImage(cgImage: bitmap)
        images.setObject(image, forKey: url as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
        latestSnippet = image
    }
    private(set) var pdfOpens = 0
    private(set) var originalImageOpens = 0
    init() { pdfs.countLimit = 6; images.totalCostLimit = 32 * 1024 * 1024; crops.totalCostLimit = 64 * 1024 * 1024; crops.countLimit = 12 }
    private final class PDFBox { let value: CGPDFDocument; init(_ value: CGPDFDocument) { self.value = value } }
    func pdf(_ url: URL) -> CGPDFDocument? {
        if let cached = pdfs.object(forKey: url as NSURL) { return cached.value }
        guard let document = CGPDFDocument(url as CFURL) else { return nil }
        pdfOpens += 1; pdfs.setObject(PDFBox(document), forKey: url as NSURL); return document
    }
    func image(_ url: URL) -> UIImage? {
        if let cached = images.object(forKey: url as NSURL) { return cached }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        originalImageOpens += 1
        images.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.scale * image.size.height * image.scale) * 4)
        return image
    }
    func croppedImage(_ url: URL, crop: NormalizedCrop, perspective: PerspectiveQuad? = nil, quarterTurns: Int = 0, enhanced: Bool = false) -> UIImage? {
        if crop == .full, perspective == nil, quarterTurns == 0, !enhanced, let cached = images.object(forKey: url as NSURL), cached.imageOrientation == .up { return cached }
        let edit = PhotoAdjustment(crop: crop, perspective: perspective, quarterTurns: quarterTurns, enhanced: enhanced)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? encoder.encode(edit) else { return nil }
        let key = "\(url.path)|\(encoded.base64EncodedString())" as NSString
        if let cached = crops.object(forKey: key) { return cached }
        guard let image = image(url) else { return nil }
        if crop == .full, perspective == nil, quarterTurns == 0, !enhanced, image.imageOrientation == .up { return image }
        guard let value = PhotoPerspective.render(image, adjustment: edit), let cut = value.cgImage else { return nil }
        crops.setObject(value, forKey: key, cost: cut.width * cut.height * 4)
        return value
    }
    /// Display only. Quantized sizes prevent one cached image for every pinch
    /// position. Full-resolution exports continue through croppedImage.
    func displayImage(_ url: URL, edit: PhotoAdjustment, pixels: CGFloat) -> UIImage? {
        guard pixels.isFinite, pixels > 0 else { return nil }
        let limit = [320, 640, 1024, 1536, 2048, 3072].first { CGFloat($0) >= pixels } ?? 3072
        let plain = edit.crop == .full && edit.perspective == nil && edit.quarterTurns == 0 && !edit.enhanced
        if plain, let latestSnippet, images.object(forKey: url as NSURL) === latestSnippet { return latestSnippet }
        let suffix: String
        if plain { suffix = "plain" }
        else {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            guard let encoded = try? encoder.encode(edit) else { return nil }
            suffix = encoded.base64EncodedString()
        }
        let key = "display|\(limit)|\(url.path)|\(suffix)" as NSString
        if let cached = crops.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let inputLimit = plain ? limit : previewInputLimit(source, edit: edit, output: limit)
        // ImageIO normalizes EXIF once. The quad and crop both refer to upright pixels.
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: inputLimit
        ] as CFDictionary) else { return nil }
        let upright = UIImage(cgImage: thumbnail)
        let result = plain ? upright : PhotoPerspective.render(upright, adjustment: edit, maxDimension: CGFloat(limit))
        guard let result, let cg = result.cgImage else { return nil }
        crops.setObject(result, forKey: key, cost: cg.bytesPerRow * cg.height)
        return result
    }

    /// A small crop needs more source samples than its final display size.
    /// Bound the intermediate bitmap even for a tiny quad on a camera original.
    private func previewInputLimit(_ source: CGImageSource, edit: PhotoAdjustment, output: Int) -> Int {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (info[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (info[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return output }
        let orientation = (info[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let sideways = (5...8).contains(orientation)
        let size = PerspectiveQuad.Size(width: sideways ? height : width, height: sideways ? width : height)
        let corrected = edit.perspective?.outputSize(for: size) ?? size
        let rotated = !edit.quarterTurns.isMultiple(of: 2)
        let croppedWidth = (rotated ? corrected.height : corrected.width) * edit.crop.width
        let croppedHeight = (rotated ? corrected.width : corrected.height) * edit.crop.height
        let needed = Double(output) * max(width, height) / max(1, croppedWidth, croppedHeight)
        let budget = min(4096, sqrt(3072.0 * 3072.0 * max(width, height) / min(width, height)))
        return max(output, Int(min(budget, ceil(needed))))
    }
    func clear() { pdfs.removeAllObjects(); images.removeAllObjects(); crops.removeAllObjects(); PDFRasterCache.shared.clear(); DiagramObjects.clear(); DiagramLabels.clear() }
}
