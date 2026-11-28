import AppKit
import ImageIO

final class ThumbnailProvider {
    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(
        label: "com.yunlu.HDRViewer.thumbnail",
        qos: .utility,
        attributes: .concurrent
    )

    init() {
        cache.countLimit = 800
    }

    func thumbnail(for item: ImageItem, maxPixelSize: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let key = cacheKey(for: item)

        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }

        queue.async {
            let cgImage = Self.makeThumbnail(url: item.url, maxPixelSize: maxPixelSize)

            DispatchQueue.main.async {
                guard let cgImage else {
                    completion(nil)
                    return
                }
                let image = NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: cgImage.width, height: cgImage.height)
                )
                self.cache.setObject(image, forKey: key)
                completion(image)
            }
        }
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private func cacheKey(for item: ImageItem) -> NSString {
        let timestamp = item.modificationDate?.timeIntervalSince1970 ?? 0
        return "\(item.url.path)|\(timestamp)" as NSString
    }

    private static func makeThumbnail(url: URL, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
