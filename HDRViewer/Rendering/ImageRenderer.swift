import MetalKit
import CoreImage

/// 一次纹理上传的取消令牌；只允许最新请求落地。
private final class TextureUploadTask {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

final class ImageRenderer: NSObject, MTKViewDelegate {

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let uploadCommandQueue: MTLCommandQueue
    private let uploadQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.textureUpload",
        qos: .userInitiated
    )
    private var uploadTask: TextureUploadTask?

    /// 新纹理已就绪，视图应重绘。主线程回调。
    var onTextureReady: (() -> Void)?

    private var texture: MTLTexture?
    private var imageSize: CGSize = .zero
    private var imageHeadroom: Float = 1.0
    private var baseImageHeadroom: Float = 1.0
    private var displayHeadroom: Float = 1.0
    /// GMNet 生成的单通道 gain map；nil 表示当前显示原始 SDR/HDR。
    private var gainMapTexture: MTLTexture?
    private var gainScale: Float = 0
    private var adjustments = ImageAdjustments.identity
    private var zoom: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    private(set) var zoomMode: ViewPreferences.ZoomMode = .fit
    /// 底部悬浮层（胶片条）的高度，视图坐标；fit 模式构图时为它让位。
    private var bottomInset: CGFloat = 0
    /// 顶部标题栏 / 工具栏让出的高度，视图坐标；全屏铺满时为 0。
    private(set) var topInset: CGFloat = 0
    /// 当前缩放相对「实际像素 1:1」的百分比；draw 时更新并回调。
    private(set) var zoomPercent: Int = 100
    /// 缩放百分比变化回调（draw 内触发，主线程）。
    var onZoomPercentChange: ((Int) -> Void)?

    /// 自由缩放是否偏离了当前模式的锚点（zoom ≠ 1）。
    var isZoomed: Bool { zoom != 1.0 }
    #if DEBUG
    private var didLogFirstDraw = false
    private var didLogFirstTextureDraw = false
    #endif

    private let toneMap: ToneMapPipeline

    init?(device: MTLDevice) {
        guard let commandQueue = device.makeCommandQueue(),
              let uploadCommandQueue = device.makeCommandQueue()
        else {
            NSLog("[HDRViewer] Metal: 无法创建 command queue")
            return nil
        }

        guard let toneMap = ToneMapPipeline(device: device) else {
            return nil
        }

        self.device = device
        self.commandQueue = commandQueue
        self.uploadCommandQueue = uploadCommandQueue
        self.toneMap = toneMap

        super.init()
    }

    deinit {
        uploadTask?.cancel()
    }

    func setDisplayHeadroom(_ headroom: Float) {
        displayHeadroom = max(headroom, 1.0)
    }

    func setZoomMode(
        _ mode: ViewPreferences.ZoomMode,
        anchorInView anchor: CGPoint? = nil,
        viewSize: CGSize = .zero
    ) {
        if let anchor,
           viewSize.width > 0,
           viewSize.height > 0,
           let previousScale = Self.scale(
               for: zoomMode,
               imageSize: imageSize,
               viewSize: viewSize,
               bottomInset: bottomInset,
               topInset: topInset
           ),
           let targetScale = Self.scale(
               for: mode,
               imageSize: imageSize,
               viewSize: viewSize,
               bottomInset: bottomInset,
               topInset: topInset
           ) {
            panOffset = Self.rebasedPan(
                panOffset: panOffset,
                anchor: anchor,
                viewSize: viewSize,
                previousScale: CGSize(width: previousScale.width * zoom, height: previousScale.height * zoom),
                targetScale: targetScale,
                previousFitShift: zoomMode == .fit ? (bottomInset - topInset) / 2 : 0,
                targetFitShift: mode == .fit ? (bottomInset - topInset) / 2 : 0
            )
        } else {
            panOffset = .zero
        }
        zoomMode = mode
        zoom = 1.0
    }

    private static func scale(
        for mode: ViewPreferences.ZoomMode,
        imageSize: CGSize,
        viewSize: CGSize,
        bottomInset: CGFloat,
        topInset: CGFloat = 0
    ) -> CGSize? {
        guard imageSize.width > 0, imageSize.height > 0,
              viewSize.width > 0, viewSize.height > 0
        else { return nil }

        switch mode {
        case .fit:
            let mapping = fitMapping(
                imageSize: imageSize,
                drawableSize: viewSize,
                topInsetPixels: Float(topInset),
                bottomInsetPixels: Float(bottomInset)
            )
            return CGSize(width: CGFloat(mapping.scale.x), height: CGFloat(mapping.scale.y))
        case .fill:
            let mapping = fillMapping(imageSize: imageSize, drawableSize: viewSize)
            return CGSize(width: CGFloat(mapping.x), height: CGFloat(mapping.y))
        case .actual:
            return CGSize(width: imageSize.width / viewSize.width, height: imageSize.height / viewSize.height)
        }
    }

    static func rebasedPan(
        panOffset: CGPoint,
        anchor: CGPoint,
        viewSize: CGSize,
        previousScale: CGSize,
        targetScale: CGSize,
        previousFitShift: CGFloat,
        targetFitShift: CGFloat
    ) -> CGPoint {
        let previousCenter = CGPoint(
            x: viewSize.width / 2 + panOffset.x,
            y: viewSize.height / 2 - panOffset.y - previousFitShift
        )
        let xRatio = targetScale.width / previousScale.width
        let yRatio = targetScale.height / previousScale.height
        return CGPoint(
            x: panOffset.x + (anchor.x - previousCenter.x) * (1 - xRatio),
            y: panOffset.y + previousFitShift - targetFitShift
                - (anchor.y - previousCenter.y) * (1 - yRatio)
        )
    }

    /// 自由缩放（0.1×–20×）。`anchorInView` 是锚点（视图坐标，y 向下）：
    /// 滚轮/捏合传指针位置（缩放围绕指针），键盘缩放传视图中心；nil 时不平移。
    func zoom(by factor: CGFloat, anchorInView point: CGPoint?, viewSize: CGSize) {
        let previous = zoom
        zoom = min(max(zoom * factor, 0.1), 20.0)
        guard let point, viewSize.width > 0, viewSize.height > 0 else { return }
        let applied = Float(zoom / previous)
        guard applied != 1 else { return }
        panOffset = Self.anchoredPan(
            panOffset: panOffset,
            anchor: point,
            viewSize: viewSize,
            factor: applied,
            fitShiftPoints: zoomMode == .fit ? (bottomInset - topInset) / 2 : 0
        )
    }

    /// 缩放锚点数学：shader 的缩放围绕图像自身中心（transform）发生，
    /// 要让锚点下的内容保持不动，中心需平移 d·(1−f)，d = 锚点 − 图像中心。
    /// 图像中心 = 视图中心 + panOffset − fit 模式的底部让位（y 向上偏移）。
    static func anchoredPan(
        panOffset: CGPoint,
        anchor: CGPoint,
        viewSize: CGSize,
        factor: Float,
        fitShiftPoints: CGFloat
    ) -> CGPoint {
        let centerX = viewSize.width / 2 + panOffset.x
        let centerY = viewSize.height / 2 - panOffset.y - fitShiftPoints
        let dx = (anchor.x - centerX) * (1 - CGFloat(factor))
        let dy = (anchor.y - centerY) * (1 - CGFloat(factor))
        // panOffset.y 正值 = 中心上移；锚点在中心下方（dy > 0）时放大要让中心上移
        // → a.y 减小 → panOffset.y 增大，故取 −dy。
        return CGPoint(x: panOffset.x + dx, y: panOffset.y - dy)
    }

    /// 键盘/菜单缩放：以视图中心为锚点（视图中心的内容保持不动）。
    func zoomFromCenter(by factor: CGFloat, viewSize: CGSize) {
        zoom(
            by: factor,
            anchorInView: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2),
            viewSize: viewSize
        )
    }

    /// 底部悬浮层高度变化时调用；draw 每帧重算 fit，无需额外失效逻辑。
    func setBottomInset(_ inset: CGFloat) {
        bottomInset = max(inset, 0)
    }

    /// 顶部标题栏 / 工具栏让出的高度；draw 每帧重算 fit。
    func setTopInset(_ inset: CGFloat) {
        topInset = max(inset, 0)
    }

    func zoom(by factor: CGFloat) {
        zoom = min(max(zoom * factor, 0.1), 20.0)
    }

    func pan(by delta: CGSize) {
        panOffset.x += delta.width
        panOffset.y += delta.height
    }

    func resetTransform() {
        zoom = 1.0
        panOffset = .zero
    }

    /// `resetView` 为 false 时保留当前的缩放/平移，用于动画换帧。
    ///
    /// 纹理创建和 `CIContext` 渲染放在串行后台队列，主线程只提交请求；
    /// 上传完成后再回主线程替换 texture / headroom 并请求重绘。
    func setImage(_ image: CIImage, metadata: ImageMetadata, resetView: Bool = true) {
        uploadTask?.cancel()
        let task = TextureUploadTask()
        uploadTask = task

        if resetView { resetTransform() }
        let headroom = max(metadata.contentHeadroom, 1.0)
        // 新纹理先回到原始 headroom；如果 SDR→HDR 开关仍然打开，
        // ImageViewController 会在 onTextureReady/缓存命中后重新应用 gain map。
        gainMapTexture = nil
        gainScale = 0
        baseImageHeadroom = headroom
        imageHeadroom = headroom
        let orientation = metadata.orientation
        // 上传过程不持有 renderer，视图关闭后 token 取消即可让它尽快结束。
        let device = self.device
        let uploadCommandQueue = self.uploadCommandQueue
        let ciContext = self.toneMap.ciContext
        let colorSpace = self.toneMap.colorSpace

        uploadQueue.async { [weak self] in
            guard !task.isCancelled else { return }
            guard let prepared = Self.prepareUpload(image: image, orientation: orientation) else {
                return
            }
            guard !task.isCancelled else { return }

            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: prepared.width,
                height: prepared.height,
                mipmapped: false
            )
            // CIContext.render 通过 CIRenderDestination 写入纹理，usage 必须包含 .shaderWrite。
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private

            guard let texture = device.makeTexture(descriptor: descriptor) else {
                NSLog("[HDRViewer] Metal: 无法创建 \(prepared.width)x\(prepared.height) 纹理")
                return
            }
            guard !task.isCancelled else { return }
            // 上传和绘制分属两条 queue，旧帧的重绘不必排在纹理上传之后。
            guard let commandBuffer = uploadCommandQueue.makeCommandBuffer() else { return }

            ciContext.render(
                prepared.image,
                to: texture,
                commandBuffer: commandBuffer,
                bounds: prepared.bounds,
                colorSpace: colorSpace
            )
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            guard commandBuffer.status == .completed else {
                NSLog("[HDRViewer] Metal: 纹理上传失败 status=\(commandBuffer.status.rawValue)")
                return
            }
            guard !task.isCancelled else { return }

            DispatchQueue.main.async {
                guard let self, self.uploadTask === task, !task.isCancelled else { return }
                self.texture = texture
                self.imageSize = prepared.size
                self.baseImageHeadroom = headroom
                self.updateImageHeadroom()
                NSLog("[HDRViewer] texture \(prepared.width)x\(prepared.height) headroom=\(self.imageHeadroom)")
                self.onTextureReady?()
            }
        }
    }

    /// 应用 GMNet gain map；`strength` 只改变显示时的指数，不需要重新推理。
    func setSDRToHDRGainMap(
        _ data: Data,
        width: Int,
        height: Int,
        qmax: Float,
        strength: Float
    ) {
        guard width > 0, height > 0, data.count >= width * height * 2 else { return }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            NSLog("[HDRViewer] Metal: 无法创建 gain map 纹理 \(width)x\(height)")
            return
        }

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * MemoryLayout<Float16>.stride
            )
        }

        gainMapTexture = texture
        updateSDRToHDRHeadroom(qmax: qmax, strength: strength)
    }

    func setSDRToHDRStrength(_ strength: Float, qmax: Float) {
        updateSDRToHDRHeadroom(qmax: qmax, strength: strength)
    }

    func setAdjustments(_ adjustments: ImageAdjustments) {
        self.adjustments = adjustments.clamped()
        updateImageHeadroom()
    }

    func clearSDRToHDR() {
        gainMapTexture = nil
        gainScale = 0
        updateImageHeadroom()
    }

    private func updateSDRToHDRHeadroom(qmax: Float, strength: Float) {
        let clamped = min(max(strength, 0), 1)
        gainScale = qmax * clamped
        updateImageHeadroom()
    }

    private func updateImageHeadroom() {
        let gainHeadroom = gainMapTexture == nil ? 1 : max(powf(2, gainScale), 1)
        imageHeadroom = max(
            1,
            max(baseImageHeadroom, gainHeadroom) * adjustments.headroomMultiplier
        )
    }

    func clear() {
        uploadTask?.cancel()
        uploadTask = nil
        texture = nil
        imageSize = .zero
        imageHeadroom = 1.0
        baseImageHeadroom = 1.0
        gainMapTexture = nil
        gainScale = 0
        resetTransform()
    }

    private struct PreparedUpload {
        let image: CIImage
        let width: Int
        let height: Int
        let size: CGSize
        let bounds: CGRect
    }

    private static func prepareUpload(
        image: CIImage,
        orientation: CGImagePropertyOrientation
    ) -> PreparedUpload? {
        var ciImage = image
        if orientation != .up {
            ciImage = ciImage.oriented(forExifOrientation: Int32(orientation.rawValue))
        }

        let maxDimension = CGFloat(RenderLimits.maxTextureDimension)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let translated = scaled.transformed(by: CGAffineTransform(
            translationX: -scaled.extent.minX,
            y: -scaled.extent.minY
        ))

        return PreparedUpload(
            image: translated,
            width: width,
            height: height,
            size: CGSize(width: width, height: height),
            bounds: CGRect(x: 0, y: 0, width: width, height: height)
        )
    }

    func draw(in view: MTKView) {
        #if DEBUG
        if !didLogFirstDraw {
            NSLog("[HDRViewer] first draw drawable=\(view.drawableSize) hasTexture=\(texture != nil)")
            didLogFirstDraw = true
        }
        if texture != nil, !didLogFirstTextureDraw {
            NSLog("[HDRViewer] first textured draw drawable=\(view.drawableSize)")
            didLogFirstTextureDraw = true
        }
        #endif

        guard let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            return
        }

        var scale = SIMD2<Float>(1, 1)
        var offset = SIMD2<Float>(0, 0)

        // 这里只判断有没有纹理，纹理本身在最后统一传给 toneMap.encode。
        if texture != nil {
            let drawableSize = view.drawableSize
            let viewSize = view.bounds.size
            var fitScale = SIMD2<Float>(1, 1)
            var fitVerticalShift: Float = 0

            if drawableSize.width > 0, drawableSize.height > 0,
               imageSize.width > 0, imageSize.height > 0 {
                switch zoomMode {
                case .fit:
                    // 完整放进「去掉顶部工具栏 / 底部胶片条后的可见区域」；
                    // 两个 inset 都从视图坐标换算成 drawable 像素。
                    let insetPixels: Float
                    if bottomInset > 0, viewSize.height > 0 {
                        insetPixels = Float(bottomInset * drawableSize.height / viewSize.height)
                    } else {
                        insetPixels = 0
                    }
                    let topInsetPixels: Float
                    if topInset > 0, viewSize.height > 0 {
                        topInsetPixels = Float(topInset * drawableSize.height / viewSize.height)
                    } else {
                        topInsetPixels = 0
                    }
                    let mapping = Self.fitMapping(
                        imageSize: imageSize,
                        drawableSize: drawableSize,
                        topInsetPixels: topInsetPixels,
                        bottomInsetPixels: insetPixels
                    )
                    fitScale = mapping.scale
                    fitVerticalShift = mapping.ndcShift
                case .fill:
                    // 等比铺满：一维正好铺满、另一维溢出裁切，宽高比不变。
                    fitScale = Self.fillMapping(imageSize: imageSize, drawableSize: drawableSize)
                case .actual:
                    // 1:1 像素：纹理像素 / 视图坐标点（Retina 上 1 纹理像素 = 2 设备像素，
                    // 与 macOS 预览的「实际大小」一致）。
                    fitScale.x = Float(imageSize.width / viewSize.width)
                    fitScale.y = Float(imageSize.height / viewSize.height)
                }
            }

            let zoomScale = Float(zoom)
            scale = SIMD2<Float>(fitScale.x * zoomScale, fitScale.y * zoomScale)
            offset = SIMD2<Float>(
                viewSize.width > 0 ? Float(panOffset.x / viewSize.width * 2.0) : 0,
                viewSize.height > 0 ? Float(panOffset.y / viewSize.height * 2.0) : 0
            )
            // fit 模式把图像中心从整窗中心上移半个 inset（fill/actual 不偏移）
            offset.y += fitVerticalShift

            // 缩放百分比：相对「实际像素 1:1」（1 纹理像素 / 1 视图点）。
            if imageSize.width > 0, viewSize.width > 0 {
                let actualScale = Float(imageSize.width / viewSize.width)
                if actualScale > 0 {
                    let percent = Int((scale.x / actualScale * 100).rounded())
                    if percent != zoomPercent {
                        zoomPercent = percent
                        onZoomPercentChange?(percent)
                    }
                }
            }
        }

        toneMap.encode(
            input: texture,
            output: drawable.texture,
            commandBuffer: commandBuffer,
            displayHeadroom: displayHeadroom,
            contentHeadroom: imageHeadroom,
            gainMap: gainMapTexture,
            gainScale: gainScale,
            adjustments: adjustments,
            scale: scale,
            offset: offset,
            clearColor: view.clearColor
        )

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    /// fit 模式的构图数学：把图像完整放进「去掉上下悬浮层后的可见区域」。
    ///
    /// 返回相对整个 drawable 的缩放，以及把图像中心从整窗中心
    /// 按 (bottomInset − topInset) / 2 平移的 NDC 垂直偏移。
    /// 两个 inset 都为 0 时与旧的整窗适配公式完全一致。
    static func fitMapping(
        imageSize: CGSize,
        drawableSize: CGSize,
        topInsetPixels: Float = 0,
        bottomInsetPixels: Float
    ) -> (scale: SIMD2<Float>, ndcShift: Float) {
        let width = Float(drawableSize.width)
        let height = Float(drawableSize.height)
        guard width > 0, height > 0, imageSize.width > 0, imageSize.height > 0,
              height - topInsetPixels - bottomInsetPixels > 0
        else { return (SIMD2(1, 1), 0) }

        let imageAspect = Float(imageSize.width / imageSize.height)
        let effectiveHeight = height - topInsetPixels - bottomInsetPixels
        let effectiveAspect = width / effectiveHeight
        let ndcShift = (bottomInsetPixels - topInsetPixels) / height

        if imageAspect > effectiveAspect {
            // 图比可见区「更高」：宽度铺满，绘制高 = 宽/宽高比 ≤ 可见区高
            return (SIMD2(1, width / (imageAspect * height)), ndcShift)
        }
        // 图比可见区「更矮」：高度铺满可见区，宽度按宽高比收缩
        return (
            SIMD2(effectiveHeight * imageAspect / width, effectiveHeight / height),
            ndcShift
        )
    }

    /// fill 模式的构图数学：等比铺满（cover）——图像的一维正好铺满窗口、
    /// 另一维溢出裁切，宽高比保持不变。
    ///
    /// 关键：基础映射（scale 1,1）本身是把图像拉伸到整窗（比例 = 窗口宽高比），
    /// 所以修正系数必须让 sx/sy = imageAspect/viewAspect 且两轴都 ≥ 1：
    /// 图更宽（ai > va）时宽度溢出裁切、高度正好铺满；图更窄时反之。
    /// 旧实现把修正系数放错了轴（单轴 >1、另一轴=1 的比例恰好相反），
    /// 导致填充模式实际是拉伸变形。
    static func fillMapping(imageSize: CGSize, drawableSize: CGSize) -> SIMD2<Float> {
        let width = Float(drawableSize.width)
        let height = Float(drawableSize.height)
        guard width > 0, height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return SIMD2(1, 1)
        }
        let imageAspect = Float(imageSize.width / imageSize.height)
        let viewAspect = width / height
        if imageAspect > viewAspect {
            return SIMD2(imageAspect / viewAspect, 1)
        }
        return SIMD2(1, viewAspect / imageAspect)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay(view.bounds)
    }
}
