import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ClipboardImage {
    static let types: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"),
        .init("public.heic"), .init("public.heif"), .init("org.webmproject.webp"), .init("com.compuserve.gif")]

    static func item(png: Data, tiff: Data) -> NSPasteboardItem {
        let image = NSPasteboardItem()
        image.setData(png, forType: .png)
        image.setData(tiff, forType: .tiff)
        return image
    }

    static func file(_ board: NSPasteboardItem) -> URL? {
        guard let raw = board.string(forType: .fileURL), let url = URL(string: raw),
              url.isFileURL, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        else { return nil }
        return url
    }

    static func available(_ board: NSPasteboard) -> Bool {
        guard let items = board.pasteboardItems, !items.isEmpty else { return false }
        return items.allSatisfy { item in
            if item.types.contains(.fileURL) { return file(item) != nil }
            return item.availableType(from: types) != nil
        }
    }

    // A clipboard sync may re-encode the image. Never accept a path or rich text
    // in its place, and never transfer ownership of a rewritten clipboard.
    static func matches(_ board: NSPasteboard, generation: Int, png: Data) -> Bool {
        let current = board.changeCount
        if current == generation { return true }
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first,
              item.availableType(from: [.string, .html, .fileURL, .URL, .rtf, .rtfd]) == nil,
              let type = item.availableType(from: types), let data = item.data(forType: type),
              data == png || samePixels(png, data) else { return false }
        return board.changeCount == current
    }

    private static func samePixels(_ lhs: Data, _ rhs: Data) -> Bool {
        func image(_ data: Data) -> CGImage? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) == 1 else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let a = image(lhs), let b = image(rhs), a.width == b.width, a.height == b.height,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        func pixels(_ image: CGImage) -> CGContext? {
            guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context
        }
        guard let left = pixels(a), let right = pixels(b) else { return false }
        return withExtendedLifetime((left, right)) {
            guard let l = left.data, let r = right.data else { return false }
            return memcmp(l, r, a.width * a.height * 4) == 0
        }
    }

    static func images(_ board: NSPasteboard) -> [Data]? {
        guard available(board), let items = board.pasteboardItems else { return nil }
        var result: [Data] = []
        var remaining = 96 * 1024 * 1024
        for item in items {
            guard let data = autoreleasepool(invoking: { png(item) }), data.count <= remaining else { return nil }
            remaining -= data.count
            result.append(data)
        }
        return result.isEmpty ? nil : result
    }

    private static func png(_ board: NSPasteboardItem) -> Data? {
        if let url = file(board) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return encode(source)
        }
        for type in types {
            if let data = board.data(forType: type),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let png = encode(source) { return png }
        }
        return nil
    }

    // Apply camera orientation and omit the source metadata, URL and rich text.
    private static func encode(_ source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
        if data.count <= ScreenshotPolicy.maximumPNGBytes { return data }
        var smaller = options
        smaller[kCGImageSourceThumbnailMaxPixelSize] = 1920
        guard let reduced = CGImageSourceCreateThumbnailAtIndex(source, 0, smaller as CFDictionary),
              let png = NSBitmapImageRep(cgImage: reduced).representation(using: .png, properties: [:]),
              png.count <= ScreenshotPolicy.maximumPNGBytes else { return nil }
        return png
    }
}
