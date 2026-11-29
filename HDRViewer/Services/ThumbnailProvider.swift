import AppKit
import ImageIO
import QuickLookThumbnailing

final class ThumbnailProvider {
    private let cache = NSCache<NSString, NSImage>()
    private let diskCache = ThumbnailDiskCache()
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
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let key = diskCache.key(
            fileID: item.fileID,
            path: item.url.path,
            modified: item.modificationDate,
            pixelSize: maxPixelSize,
            scale: scale
        )
        let cacheKey = key as NSString

        if let cached = cache.object(forKey: cacheKey) {
            completion(cached)
            return
        }

        let currentGeneration = generation

        queue.async { [weak self] in
            guard let self else { return }

            // 命中磁盘缓存时不必再解码或走 Quick Look。
            if let cgImage = self.diskCache.load(key) {
                DispatchQueue.main.async {
                    guard self.generation == currentGeneration else { return }
                    completion(self.cacheImage(cgImage, key: cacheKey))
                }
                return
            }

            if item.url.pathExtension.lowercased() == "jxl" {
                // JXL 没有 ImageIO 支持；用系统 Quick Look 生成缩略图，避免全量解码。
                DispatchQueue.main.async {
                    guard self.generation == currentGeneration else { return }
                    self.generateQuickLookThumbnail(
                        for: item,
                        maxPixelSize: maxPixelSize,
                        scale: scale,
                        generation: currentGeneration,
                        key: cacheKey,
                        completion: completion
                    )
                }
                return
            }

            let cgImage = Self.makeImageIOThumbnail(url: item.url, maxPixelSize: maxPixelSize)

            DispatchQueue.main.async {
                guard self.generation == currentGeneration else { return }
                guard let cgImage else {
                    completion(nil)
                    return
                }
                self.diskCache.store(cgImage, key: key)
                completion(self.cacheImage(cgImage, key: cacheKey))
            }
        }
    }

    /// 只清内存缓存；磁盘缓存按文件 ID/mtime 作废，可继续复用。
    func removeAll() {
        generation &+= 1
        cache.removeAllObjects()
    }

    func diskCacheSize(completion: @escaping (Int64) -> Void) {
        diskCache.size(completion: completion)
    }

    /// 清空内存和磁盘缓存，回调返回释放的磁盘字节数。
    func clearDiskCache(completion: @escaping (Int64) -> Void) {
        generation &+= 1
        cache.removeAllObjects()
        diskCache.removeAll(completion: completion)
    }

    private func cacheImage(_ cgImage: CGImage, key: NSString) -> NSImage {
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
        cache.setObject(image, forKey: key, cost: cgImage.width * cgImage.height * 4)
        return image
    }

    private func generateQuickLookThumbnail(
        for item: ImageItem,
        maxPixelSize: CGFloat,
        scale: CGFloat,
        generation: UInt64,
        key: NSString,
        completion: @escaping (NSImage?) -> Void
    ) {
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

                self.cache.setObject(
                    image,
                    forKey: key,
                    cost: Int(maxPixelSize * maxPixelSize * scale * scale * 4)
                )
                if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    self.diskCache.store(cgImage, key: key as String)
                }
                completion(image)
            }
        }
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
