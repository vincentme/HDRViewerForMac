import Darwin
import Foundation

/// 已解码图像的内存预算。0 表示按物理内存与启动可用内存自动取值。
enum MemoryCachePreferences {
    static let key = "HDRViewer.memoryCacheLimitBytes"

    /// 自动值在首次访问时确定：物理内存的 1/3，且不超过启动可用内存的一半，
    /// 限制在 2–32GB。可用内存取 free + inactive + speculative 页。
    static let recommendedBytes: Int = recommendedBytes(
        physicalMemory: Int(ProcessInfo.processInfo.physicalMemory),
        availableMemory: availableMemoryBytes()
    )

    /// 纯函数，便于测试不同物理内存 / 可用内存组合。
    static func recommendedBytes(physicalMemory: Int, availableMemory: Int?) -> Int {
        let physical = max(physicalMemory, 0)
        let byPhysical = physical / 3
        let byAvailable = availableMemory.map { max($0, 0) / 2 } ?? (physical / 4)
        let target = min(byPhysical, byAvailable)
        return min(max(target, 2 * 1024 * 1024 * 1024), 32 * 1024 * 1024 * 1024)
    }

    static var storedValue: Int {
        UserDefaults.standard.integer(forKey: key)
    }

    static var configuredBytes: Int {
        storedValue > 0 ? storedValue : recommendedBytes
    }

    /// 已解码图像缓存可用的部分：总预算减去缩略图/预览/gain map/帧缓存。
    static var decodedImageBytes: Int {
        DerivedMemoryBudget.decodedImageBytes(configuredBytes)
    }

    static func set(_ bytes: Int) {
        if bytes > 0 {
            UserDefaults.standard.set(bytes, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func formatted(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    private static func availableMemoryBytes() -> Int? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { raw in
            raw.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { pointer in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, pointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pageSize = Int64(vm_kernel_page_size)
        let pages = Int64(stats.free_count)
            + Int64(stats.inactive_count)
            + Int64(stats.speculative_count)
        return Int(pages * pageSize)
    }
}

/// 把总预算拆成「小图 NSCache」和「大图 LRU 槽位」两部分。
struct MemoryCacheBudget {
    let smallLimit: Int
    let largeLimit: Int
    let maxLargeItemCost: Int
    let maxLargeEntries: Int

    init(totalBytes: Int) {
        let total = max(totalBytes, 1024 * 1024 * 1024)
        smallLimit = min(total / 4, 1024 * 1024 * 1024)
        largeLimit = total - smallLimit
        maxLargeItemCost = min(2 * 1024 * 1024 * 1024, max(768 * 1024 * 1024, total / 8))
        maxLargeEntries = max(3, min(32, largeLimit / (256 * 1024 * 1024)))
    }
}

/// 从总预算中按比例分配其它内存缓存；剩余部分留给已解码图像缓存，
/// 保证各缓存上限之和与设置值一致，而不是在设置值之外额外叠加。
enum DerivedMemoryBudget {
    private static let mb = 1024 * 1024

    static func thumbnailBytes(
        _ total: Int = MemoryCachePreferences.configuredBytes
    ) -> Int {
        clamped(total * 5 / 100, lower: 128 * mb, upper: 512 * mb)
    }

    static func previewBytes(
        _ total: Int = MemoryCachePreferences.configuredBytes
    ) -> Int {
        clamped(total * 2 / 100, lower: 64 * mb, upper: 256 * mb)
    }

    static func gainMapBytes(
        _ total: Int = MemoryCachePreferences.configuredBytes
    ) -> Int {
        clamped(total * 8 / 100, lower: 256 * mb, upper: 1024 * mb)
    }

    static func frameBytes(
        _ total: Int = MemoryCachePreferences.configuredBytes
    ) -> Int {
        clamped(total * 5 / 100, lower: 128 * mb, upper: 512 * mb)
    }

    /// 已解码图像缓存使用剩余预算，至少保留 1GB。
    static func decodedImageBytes(
        _ total: Int = MemoryCachePreferences.configuredBytes
    ) -> Int {
        let others = thumbnailBytes(total) + previewBytes(total)
            + gainMapBytes(total) + frameBytes(total)
        return max(total - others, 1024 * mb)
    }

    private static func clamped(_ value: Int, lower: Int, upper: Int) -> Int {
        min(max(value, lower), upper)
    }
}

/// 已解码图像的二级内存缓存：小图进 NSCache，大图进按字节预算淘汰的 LRU。
/// 线程契约：所有入口都在主线程调用。
final class DecodedImageCache {
    enum Location: Equatable {
        case small
        case large
        case skipped
    }

    private final class CachedImage {
        let loaded: LoadedImage

        init(_ loaded: LoadedImage) {
            self.loaded = loaded
        }
    }

    private struct LargeEntry {
        let key: String
        let loaded: LoadedImage
        let cost: Int
    }

    private let cache = NSCache<NSString, CachedImage>()
    /// 单张小于此值的图进 `NSCache`，更大的进大图 LRU 槽位。
    private let maxSmallItemCost = 256 * 1024 * 1024
    private var smallCacheLimit = 0
    /// 预取在解码前估算字节数，超过这个值直接放弃。
    private(set) var maxLargeItemCost = 0
    private var largeCacheLimit = 0
    private var maxLargeEntries = 0

    private var largeEntries: [LargeEntry] = []
    private var currentLargeKey: String?

    init(totalBytes: Int = MemoryCachePreferences.decodedImageBytes) {
        applyBudget(totalBytes: totalBytes)
    }

    func applyBudget(totalBytes: Int) {
        let budget = MemoryCacheBudget(totalBytes: totalBytes)
        smallCacheLimit = budget.smallLimit
        maxLargeItemCost = budget.maxLargeItemCost
        largeCacheLimit = budget.largeLimit
        maxLargeEntries = budget.maxLargeEntries

        cache.totalCostLimit = smallCacheLimit
        removeAll()
        NSLog("[HDRViewer] decoded image cache total=\(MemoryCachePreferences.formatted(budget.smallLimit + budget.largeLimit)) small=\(MemoryCachePreferences.formatted(budget.smallLimit)) large=\(MemoryCachePreferences.formatted(budget.largeLimit))")
    }

    func removeAll() {
        cache.removeAllObjects()
        largeEntries.removeAll()
        currentLargeKey = nil
    }

    /// 系统内存压力下裁掉非当前图的大图缓存；`fraction == 0` 时同时清空小图
    /// NSCache。当前正在显示的图像已经上传为 Metal 纹理，清掉缓存条目是安全的。
    func trimNonCurrent(toFraction fraction: Double, keeping keys: Set<String>) {
        let target = Int(Double(largeCacheLimit) * min(max(fraction, 0), 1))
        if fraction <= 0 {
            cache.removeAllObjects()
        }
        var total = largeEntries.reduce(0) { $0 + $1.cost }
        while total > target {
            guard let index = largeEntries.firstIndex(where: {
                !keys.contains($0.key) && $0.key != currentLargeKey
            }) else { break }
            total -= largeEntries[index].cost
            largeEntries.remove(at: index)
        }
    }

    func contains(key: String) -> Bool {
        cache.object(forKey: key as NSString) != nil
            || largeEntries.contains { $0.key == key }
    }

    /// 只读探测缓存，不改变大图 LRU 顺序；用于幻灯片判断下一张是否已预热。
    func peekImage(for key: String) -> LoadedImage? {
        if let cached = cache.object(forKey: key as NSString) {
            return cached.loaded
        }
        return largeEntries.first { $0.key == key }?.loaded
    }

    /// 命中时返回图像并把大图槽位移到最近使用；未命中返回 nil。
    func immediateImage(for key: String) -> LoadedImage? {
        if let cached = cache.object(forKey: key as NSString) {
            return cached.loaded
        }
        guard let index = largeEntries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = largeEntries.remove(at: index)
        largeEntries.append(entry)
        return entry.loaded
    }

    /// 小图/大图分别入缓存；返回实际落点，调用方据此决定是否 pin。
    @discardableResult
    func store(_ loaded: LoadedImage, key: String) -> Location {
        // 大图走代理解码时，实际驻留的是代理尺寸，缓存成本要按它算。
        let extent = loaded.image.extent
        let cost = Int(max(extent.width, 1) * max(extent.height, 1)) * 8
        if cost <= maxSmallItemCost {
            cache.setObject(CachedImage(loaded), forKey: key as NSString, cost: cost)
            largeEntries.removeAll { $0.key == key }
            if currentLargeKey == key { currentLargeKey = nil }
            return .small
        }

        guard cost <= maxLargeItemCost else {
            NSLog("[HDRViewer] skip cache \(loaded.metadata.width)x\(loaded.metadata.height) \(cost / 1024 / 1024)MB")
            return .skipped
        }
        insertLargeEntry(loaded, key: key, cost: cost)
        return .large
    }

    /// 当前显示的图像不能被 LRU 淘汰；非大图或不存在时清除 pin。
    func pin(key: String?) {
        guard let key, largeEntries.contains(where: { $0.key == key }) else {
            currentLargeKey = nil
            return
        }
        currentLargeKey = key
    }

    /// 预取命中大图时刷新 LRU；返回是否命中。
    func touchLarge(key: String) -> Bool {
        guard let index = largeEntries.firstIndex(where: { $0.key == key }) else { return false }
        let entry = largeEntries.remove(at: index)
        largeEntries.append(entry)
        return true
    }

    private func insertLargeEntry(_ loaded: LoadedImage, key: String, cost: Int) {
        // 同一 key 之前可能是小图缓存，换成大图后不能继续命中小图旧版本。
        cache.removeObject(forKey: key as NSString)
        largeEntries.removeAll { $0.key == key }
        largeEntries.append(LargeEntry(key: key, loaded: loaded, cost: cost))
        trimLargeEntries()
    }

    private func trimLargeEntries() {
        var total = largeEntries.reduce(0) { $0 + $1.cost }
        while largeEntries.count > maxLargeEntries || total > largeCacheLimit {
            guard let index = largeEntries.firstIndex(where: { $0.key != currentLargeKey }) else { break }
            total -= largeEntries[index].cost
            largeEntries.remove(at: index)
        }
    }
}
