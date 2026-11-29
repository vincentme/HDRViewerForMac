import AppKit
import ImageIO
import QuickLookThumbnailing

final class ThumbnailProvider {
    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(
        label: "com.yunlu.HDRViewer.thumbnail",
        qos: .utility,
        attributes: .concurrent
    )
    private var generation: UInt64 = 0

    init() {
        cache.countLimit = 600
        cache.totalCostLimit = 256 * 1024 * 1024
    }

    func thumbnail(for item: ImageItem, maxPixelSize: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let key = cacheKey(for: item)

        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }

        let currentGeneration = generation

        // JXL 没有 ImageIO 支持；用系统 Quick Look 生成缩略图，避免全量解码。
        if item.url.pathExtension.lowercased() == "jxl" {
            generateQuickLookThumbnail(
                for: item,
                maxPixelSize: maxPixelSize,
                generation: currentGeneration,
                key: key,
                completion: completion
            )
            return
        }

        queue.async {
            let cgImage = Self.makeImageIOThumbnail(url: item.url, maxPixelSize: maxPixelSize)

            DispatchQueue.main.async {
                guard self.generation == currentGeneration else { return }
                guard let cgImage else {
                    completion(nil)
                    return
                }
                let image = NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: cgImage.width, height: cgImage.height)
                )
                let cost = cgImage.width * cgImage.height * 4
                self.cache.setObject(image, forKey: key, cost: cost)
                completion(image)
            }
        }
    }

    func removeAll() {
        generation &+= 1
        cache.removeAllObjects()
    }

    private func generateQuickLookThumbnail(
        for item: ImageItem,
        maxPixelSize: CGFloat,
        generation: UInt64,
        key: NSString,
        completion: @escaping (NSImage?) -> Void
    ) {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: maxPixelSize, height: maxPixelSize),
            scale: scale,
            representationTypes: .thumbnail
        )

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, error in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                guard error == nil, let image = representation?.nsImage else {
                    completion(nil)
                    return
                }
                let cost = Int(maxPixelSize * maxPixelSize * scale * scale * 4)
                self.cache.setObject(image, forKey: key, cost: cost)
                completion(image)
            }
        }
    }

    private func cacheKey(for item: ImageItem) -> NSString {
        let timestamp = item.modificationDate?.timeIntervalSince1970 ?? 0
        return "\(item.url.path)|\(timestamp)" as NSString
    }

    private static func makeImageIOThumbnail(url: URL, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
