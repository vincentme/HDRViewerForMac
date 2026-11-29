import AppKit
import QuickLookThumbnailing

/// 慢解码格式（JXL）的过渡预览：直接取系统 Quick Look 缩略图，先出图再等全分辨率。
final class PreviewProvider {
    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 24
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func preview(for item: ImageItem, maxPixelSize: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let key = "\(item.url.path)|\(item.modificationDate?.timeIntervalSince1970 ?? 0)|\(Int(maxPixelSize))" as NSString

        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }

        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: maxPixelSize, height: maxPixelSize),
            scale: scale,
            representationTypes: .thumbnail
        )

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, error in
            DispatchQueue.main.async {
                guard let self, error == nil, let image = representation?.nsImage else {
                    completion(nil)
                    return
                }
                self.cache.setObject(
                    image,
                    forKey: key,
                    cost: Int(maxPixelSize * maxPixelSize * scale * scale * 4)
                )
                completion(image)
            }
        }
    }
}
