import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures as they are sent: upright, small enough for a weak signal, and with nothing of the camera's own.
public enum SitePicture {
    /// The longest side: a sign across a room and the labels on a panel can still be read.
    public static let side = 3072
    /// A scanned page's: a letter sheet at about 200 dots an inch.
    public static let pageSide = 2200

    /// A JPEG made anew from the pixels alone, so no place, time, camera or thumbnail comes along. Nil when the data
    /// is no picture.
    public static func jpeg(_ original: Data, side: Int = side) -> Data? {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary) else { return nil }
        let made = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(made, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        // (no properties but how hard to squeeze)
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? made as Data : nil
    }

    /// The scanned pages as one PDF, each a picture as above. Nil when any of them can't be read.
    public static func pdf(_ pages: [Data]) -> Data? {
        let made = NSMutableData()
        guard !pages.isEmpty, let consumer = CGDataConsumer(data: made), let pdf = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        for page in pages {
            guard let small = jpeg(page, side: pageSide), let provider = CGDataProvider(data: small as CFData),
                  let picture = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
            // (two dots to a point, so that it opens at a readable size)
            var box = CGRect(x: 0, y: 0, width: CGFloat(picture.width) / 2, height: CGFloat(picture.height) / 2)
            pdf.beginPage(mediaBox: &box)
            pdf.draw(picture, in: box)
            pdf.endPage()
        }
        pdf.closePDF()
        return made as Data
    }
}
