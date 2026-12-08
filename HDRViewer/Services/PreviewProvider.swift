import AppKit
import QuickLookThumbnailing

/// 慢解码格式（JXL/RAW）的过渡预览：直接取系统 Quick Look 缩略图，先出图再等全分辨率。
final class PreviewProvider {
    private let cache = NSCache<NSString, NSImage>()
    /// 同一张图连续切换时复用进行中的请求，避免重复生成 Quick Look 缩略图。
    private var inFlight: [NSString: [(NSImage?) -> Void]] = [:]

    init() {
        cache.countLimit = 24
        cache.totalCostLimit = DerivedMemoryBudget.previewBytes()
    }

    /// 内存缓存上限变化时立即生效。
    func applyMemoryBudget() {
        cache.totalCostLimit = DerivedMemoryBudget.previewBytes()
        cache.removeAllObjects()
    }

    /// 只在主线程调用；完成回调也在主线程。
    func preview(for item: ImageItem, maxPixelSize: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let key = "\(item.cacheKey)|\(Int(maxPixelSize))|\(Int(scale))" as NSString

        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }

        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            return
        }
        inFlight[key] = [completion]

        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: maxPixelSize, height: maxPixelSize),
            scale: scale,
            representationTypes: .thumbnail
        )

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, error in
            DispatchQueue.main.async {
                guard let self else { return }
                let image = error == nil ? representation?.nsImage : nil
                if let image {
                    self.cache.setObject(
                        image,
                        forKey: key,
                        cost: Int(maxPixelSize * maxPixelSize * scale * scale * 4)
                    )
                }
                // 一次失败也要唤醒所有等待者，否则上层会一直等不到预览回调。
                let callbacks = self.inFlight.removeValue(forKey: key) ?? []
                callbacks.forEach { $0(image) }
            }
        }
    }
}
