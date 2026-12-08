import Foundation
import CoreImage
import CoreGraphics
import ImageIO

enum FrameProviderError: LocalizedError {
    case outOfRange
    case cannotDecode

    var errorDescription: String? {
        switch self {
        case .outOfRange:
            return L10n.t("帧序号超出范围", "Frame index out of range")
        case .cannotDecode:
            return L10n.t("无法解码该帧", "Could not decode this frame")
        }
    }
}

/// 按帧提供像素。实现保证 `frame(at:)` 在同一实例上是串行的。
protocol FrameProvider: AnyObject {
    var frameCount: Int { get }
    func frame(at index: Int) throws -> CIImage
}

/// ImageIO 的多帧容器：HEICS / 动画 AVIF / 动画 WebP / GIF / APNG / 多页 TIFF。
///
/// 帧按需解码，内存里只保留调用方（`FrameCache`）要显示的那几帧；
/// 这对几十帧的 HEICS 或上千帧的 GIF 都很关键。
final class ImageIOFrameProvider: FrameProvider {
    let frameCount: Int

    private let source: CGImageSource
    private let decodeOptions: CFDictionary?
    private let lock = NSLock()

    init?(source: CGImageSource) {
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }

        self.source = source
        self.frameCount = count

        var options: [CFString: Any] = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR]
        if #available(macOS 26.0, *) {
            options[kCGImageSourceDecodeRequestOptions] = [kCGComputeHDRStats: true]
        }
        self.decodeOptions = options as CFDictionary
    }

    func frame(at index: Int) throws -> CIImage {
        guard index >= 0, index < frameCount else { throw FrameProviderError.outOfRange }

        lock.lock()
        defer { lock.unlock() }

        var cgImage = CGImageSourceCreateImageAtIndex(source, index, decodeOptions)
        if cgImage == nil {
            cgImage = CGImageSourceCreateImageAtIndex(source, index, nil)
        }
        guard let cgImage else { throw FrameProviderError.cannotDecode }
        return CIImage(cgImage: cgImage)
    }
}

/// 已经全部解到内存的帧序列（JXL 动画走这条路径：libjxl 只能顺序解码）。
final class StaticFrameProvider: FrameProvider {
    private let images: [CIImage]

    var frameCount: Int { images.count }

    init(images: [CIImage]) {
        self.images = images
    }

    func frame(at index: Int) throws -> CIImage {
        guard index >= 0, index < images.count else { throw FrameProviderError.outOfRange }
        return images[index]
    }
}

/// 已解码帧的 LRU 缓存。按字节预算淘汰，避免上下翻动画时反复解码。
///
/// 帧解码在 `frameQueue` 上完成，展示 / 换图在主线程，两个线程都会读写；
/// 所有公开入口都用 `lock` 保护，内部方法要求调用方已持有锁。
final class FrameCache {
    private struct Entry {
        let image: CIImage
        let cost: Int
    }

    private let lock = NSLock()
    private var storage: [Int: Entry] = [:]
    /// 末尾是最近使用的帧。
    private var order: [Int] = []
    private var totalCost = 0
    private var budget: Int

    init(budgetBytes: Int = 256 * 1024 * 1024) {
        self.budget = max(budgetBytes, 16 * 1024 * 1024)
    }

    /// 内存缓存上限变化时立即生效，超出新预算的旧帧按 LRU 淘汰。
    func applyBudget(_ bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        budget = max(bytes, 16 * 1024 * 1024)
        evictIfNeeded()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    var usedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCost
    }

    func image(for index: Int) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = storage[index] else { return nil }
        touch(index)
        return entry.image
    }

    func store(_ image: CIImage, for index: Int) {
        let cost = Self.cost(of: image)
        // 单帧就超过预算时不缓存，避免把整个缓存挤空。
        guard cost <= budget else { return }

        lock.lock()
        defer { lock.unlock() }
        if let old = storage[index] {
            totalCost -= old.cost
            order.removeAll { $0 == index }
        }
        storage[index] = Entry(image: image, cost: cost)
        order.append(index)
        totalCost += cost
        evictIfNeeded()
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
        order.removeAll()
        totalCost = 0
    }

    /// 调用方需持有 `lock`。
    private func touch(_ index: Int) {
        guard let position = order.firstIndex(of: index) else { return }
        order.remove(at: position)
        order.append(index)
    }

    /// 调用方需持有 `lock`。
    private func evictIfNeeded() {
        while totalCost > budget, let oldest = order.first {
            order.removeFirst()
            if let entry = storage.removeValue(forKey: oldest) {
                totalCost -= entry.cost
            }
        }
    }

    /// 按像素尺寸估算：CIImage 背后是 8 字节/像素的 RGBAh/float 缓冲。
    private static func cost(of image: CIImage) -> Int {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return 0 }
        return Int(extent.width) * Int(extent.height) * 8
    }
}
