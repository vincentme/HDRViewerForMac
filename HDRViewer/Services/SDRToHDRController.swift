import Foundation
import CoreImage
import CoreGraphics

enum SDRToHDRState: Equatable {
    case unavailable
    case idle
    case processing
    case ready
    case failed(String)

    var isEnabled: Bool {
        switch self {
        case .processing, .ready, .failed:
            return true
        case .unavailable, .idle:
            return false
        }
    }
}

/// 负责当前图片的 GMNet 生命周期：可用性判断、后台推理、缓存、取消和状态。
final class SDRToHDRController {
    static let modelVersion = "GMNet-realworld-1024-2048-f32-v2"

    var onStateChange: ((SDRToHDRState) -> Void)?
    var onGainMap: ((SDRToHDRGainMap) -> Void)?
    var onClear: (() -> Void)?

    private let inference = SDRToHDRInference()
    private let cache = NSCache<NSString, GainMapBox>()
    private var generation: UInt64 = 0
    private var currentItem: ImageItem?
    private var currentLoaded: LoadedImage?
    private var enabled = ViewPreferences.sdrToHDREnabled
    private(set) var strength = ViewPreferences.sdrToHDRStrength
    private(set) var state: SDRToHDRState = .idle
    /// 当前图片最近一次 GMNet 端到端耗时（含排队）；缓存命中时为首次耗时。
    private(set) var lastInferenceDuration: TimeInterval?
    private(set) var lastInferenceWasCacheHit = false
    private(set) var lastInferenceMetrics: SDRToHDRInferenceMetrics?
    private var prefetchInFlight: Set<String> = []
    private var prefetchFailedKeys: Set<String> = []
    private var prefetchGeneration: UInt64 = 0

    private final class GainMapBox {
        let gainMap: SDRToHDRGainMap
        let metrics: SDRToHDRInferenceMetrics
        /// 首次推理从入队到主线程回调的端到端时间。
        let wallDuration: TimeInterval

        init(
            gainMap: SDRToHDRGainMap,
            metrics: SDRToHDRInferenceMetrics,
            wallDuration: TimeInterval
        ) {
            self.gainMap = gainMap
            self.metrics = metrics
            self.wallDuration = wallDuration
        }
    }

    init() {
        // gain map 很小（2048×1280 Float16 约 5MB），但用户前后翻图时需要
        // 保留足够多的结果；不能按图片解码缓存的容量来配置。
        cache.countLimit = 32
        cache.totalCostLimit = DerivedMemoryBudget.gainMapBytes()
    }

    /// 内存缓存上限变化时立即生效。
    func applyMemoryBudget() {
        cache.totalCostLimit = DerivedMemoryBudget.gainMapBytes()
        cache.removeAllObjects()
    }

    var isAvailable: Bool { inference.isAvailable }
    var isEnabled: Bool { enabled }

    /// 当前图片是否是适合 GMNet 的 SDR 单帧图。
    /// RAW 是场景线性数据，即使 EDR=0 让实测峰值回到 1.0 也不适合 GMNet。
    static func supports(_ loaded: LoadedImage) -> Bool {
        loaded.metadata.frameCount <= 1
            && !loaded.metadata.isRAW
            && loaded.metadata.contentHeadroom <= 1.01
    }

    func prepare(loaded: LoadedImage, item: ImageItem) {
        currentLoaded = loaded
        if currentItem?.isSameFile(as: item) != true {
            lastInferenceDuration = nil
            lastInferenceWasCacheHit = false
            lastInferenceMetrics = nil
        }
        // 同一张图从代理升级到全尺寸时不需要重跑网络；已有的 gain map 仍适用。
        if enabled,
           state == .processing,
           currentItem?.isSameFile(as: item) == true {
            currentItem = item
            return
        }
        currentItem = item
        generation &+= 1
        let token = generation

        guard Self.supports(loaded), inference.isAvailable else {
            // 保留用户开关，但当前图片不能生成。
            lastInferenceMetrics = nil
            state = .unavailable
            onClear?()
            onStateChange?(state)
            return
        }

        guard enabled else {
            lastInferenceMetrics = nil
            state = .idle
            onClear?()
            onStateChange?(state)
            return
        }

        let key = Self.cacheKey(for: item, loaded: loaded)
        if let cached = cache.object(forKey: key) {
            NSLog("[HDRViewer] GMNet cache hit \(item.displayPath)")
            lastInferenceDuration = cached.wallDuration
            lastInferenceWasCacheHit = true
            lastInferenceMetrics = cached.metrics
            state = .ready
            onGainMap?(cached.gainMap)
            onStateChange?(state)
            return
        }
        NSLog("[HDRViewer] GMNet cache miss \(item.displayPath)")

        lastInferenceDuration = nil
        lastInferenceWasCacheHit = false
        lastInferenceMetrics = nil
        state = .processing
        onClear?()
        onStateChange?(state)

        let startedAt = CFAbsoluteTimeGetCurrent()
        inference.infer(
            image: loaded.image,
            orientation: loaded.metadata.orientation
        ) { [weak self] result in
            guard let self else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
            switch result {
            case .success(let inferenceResult):
                let gainMap = inferenceResult.gainMap
                // 即使用户已经切走，结果仍然是这张图的合法 gain map；
                // 写缓存后返回时直接命中，避免 HDR 效果消失。
                self.cache.setObject(
                    GainMapBox(
                        gainMap: gainMap,
                        metrics: inferenceResult.metrics,
                        wallDuration: elapsed
                    ),
                    forKey: key,
                    cost: gainMap.data.count
                )
                guard self.generation == token,
                      self.currentItem?.isSameFile(as: item) == true else {
                    return
                }
                self.lastInferenceDuration = elapsed
                self.lastInferenceMetrics = inferenceResult.metrics
                self.state = .ready
                self.onGainMap?(gainMap)
                self.onStateChange?(self.state)
            case .failure(let error):
                guard self.generation == token,
                      self.currentItem?.isSameFile(as: item) == true else {
                    return
                }
                self.lastInferenceDuration = elapsed
                self.lastInferenceMetrics = nil
                let message = error.localizedDescription
                self.state = .failed(message)
                NSLog("[HDRViewer] GMNet failed: \(message)")
                self.onStateChange?(self.state)
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        ViewPreferences.sdrToHDREnabled = enabled
        guard let currentLoaded, let currentItem else { return }

        if enabled {
            prepare(loaded: currentLoaded, item: currentItem)
        } else {
            generation &+= 1
            // 关闭开关只停用显示，不丢缓存；再次打开时直接复用已有的 gain map。
            // 用户要释放这部分内存时使用「设置 → 缓存与预取 → 清理 SDR→HDR 缓存」。
            cancelPrefetch()
            lastInferenceDuration = nil
            lastInferenceWasCacheHit = false
            lastInferenceMetrics = nil
            state = Self.supports(currentLoaded) && inference.isAvailable ? .idle : .unavailable
            onClear?()
            onStateChange?(state)
        }
    }

    func setStrength(_ strength: Float) {
        self.strength = ViewPreferences.quantizedSDRToHDRStrength(strength)
        ViewPreferences.sdrToHDRStrength = self.strength
    }

    /// 全局开关开启时，为已预取的邻图后台生成 gain map；不改变当前画面。
    /// 预取使用独立低优先级队列，避免阻塞用户切到的当前图。
    /// `force` 用于幻灯片：不依赖「AI HDR 邻图预取」开关，保证下一张已就绪。
    func prefetch(loaded: LoadedImage, item: ImageItem, force: Bool = false) {
        guard enabled,
              force || PrefetchPreferences.sdrToHDRPrefetchEnabled,
              !MemoryPressureMonitor.shared.shouldPausePrefetch,
              inference.isAvailable,
              Self.supports(loaded),
              currentItem?.isSameFile(as: item) != true
        else { return }

        let key = Self.cacheKey(for: item, loaded: loaded)
        let keyString = key as String
        guard cache.object(forKey: key) == nil, !prefetchInFlight.contains(keyString) else {
            return
        }
        prefetchInFlight.insert(keyString)
        let prefetchToken = prefetchGeneration
        let startedAt = CFAbsoluteTimeGetCurrent()

        inference.infer(
            image: loaded.image,
            orientation: loaded.metadata.orientation,
            priority: .prefetch
        ) { [weak self] result in
            guard let self, self.prefetchGeneration == prefetchToken else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
            self.prefetchInFlight.remove(keyString)
            guard self.enabled,
                  force || PrefetchPreferences.sdrToHDRPrefetchEnabled,
                  !MemoryPressureMonitor.shared.shouldPausePrefetch
            else { return }

            switch result {
            case .success(let inferenceResult):
                self.prefetchFailedKeys.remove(keyString)
                self.cache.setObject(
                    GainMapBox(
                        gainMap: inferenceResult.gainMap,
                        metrics: inferenceResult.metrics,
                        wallDuration: elapsed
                    ),
                    forKey: key,
                    cost: inferenceResult.gainMap.data.count
                )
            case .failure(let error):
                self.prefetchFailedKeys.insert(keyString)
                NSLog("[HDRViewer] GMNet prefetch failed: \(error.localizedDescription)")
            }
        }
    }

    /// 幻灯片切换前检查：这张图的 gain map 是否已经可用（或已经确定无法生成）。
    /// 不在缓存里、也没有失败记录时返回 false，上层可以短暂延后切换。
    func hasCachedGainMap(for item: ImageItem, loaded: LoadedImage) -> Bool {
        let key = Self.cacheKey(for: item, loaded: loaded) as String
        return cache.object(forKey: key as NSString) != nil || prefetchFailedKeys.contains(key)
    }

    /// 内存压力、关闭预取或切目录时作废在途预取；严重压力可顺便释放缓存。
    func cancelPrefetch(trimCache: Bool = false) {
        prefetchGeneration &+= 1
        prefetchInFlight.removeAll()
        if trimCache {
            prefetchFailedKeys.removeAll()
            cache.removeAllObjects()
        }
    }

    func clear() {
        generation &+= 1
        cancelPrefetch(trimCache: true)
        currentItem = nil
        currentLoaded = nil
        lastInferenceDuration = nil
        lastInferenceWasCacheHit = false
        lastInferenceMetrics = nil
        state = .idle
        onClear?()
        onStateChange?(state)
    }

    private static func cacheKey(for item: ImageItem, loaded: LoadedImage) -> NSString {
        // GMNet 只用 ≤4096 长边代理；同一张图从 4096 代理升级到全尺寸时
        // 模型实际输入尺寸相同，避免在 1:1 时重复推理一遍。
        let extent = loaded.image.extent
        let cap = 4096.0
        let scale = min(1.0, cap / max(extent.width, extent.height))
        let width = Int((extent.width * scale).rounded())
        let height = Int((extent.height * scale).rounded())
        return "\(item.cacheKey)|\(modelVersion)|\(width)x\(height)" as NSString
    }
}
