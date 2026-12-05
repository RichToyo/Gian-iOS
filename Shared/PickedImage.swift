import UIKit
import UniformTypeIdentifiers

/// Images the Host and its Agents can read: the Host treats only PNG, JPEG,
/// GIF and WebP as images, so camera formats (HEIC) become JPEG, and very
/// large images are scaled down so Agents accept them.
enum PickedImage {
    struct Prepared { var data: Data; var mime: String; var fileExtension: String }

    static let readable: [String: String] = ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp"]
    static let comfortableBytes = 5 * 1024 * 1024
    static let longestSide: CGFloat = 2560

    static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()

    static func prepare(_ data: Data, type: UTType?) -> Prepared? {
        if let mime = type?.preferredMIMEType, let ext = readable[mime], data.count <= comfortableBytes {
            return Prepared(data: data, mime: mime, fileExtension: ext)
        }
        guard let image = UIImage(data: data) else { return nil }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let factor = data.count > comfortableBytes ? min(1, longestSide / max(pixels.width, pixels.height)) : 1
        let size = CGSize(width: (pixels.width * factor).rounded(), height: (pixels.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Drawing bakes the photo's orientation into the pixels.
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            UIColor.white.setFill()  // JPEG has no transparency
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return Prepared(data: jpeg, mime: "image/jpeg", fileExtension: "jpg")
    }
}
