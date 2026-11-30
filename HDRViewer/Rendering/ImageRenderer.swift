import MetalKit
import CoreImage

final class ImageRenderer: NSObject, MTKViewDelegate {

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue

    private var texture: MTLTexture?
    private var imageSize: CGSize = .zero
    private var imageHeadroom: Float = 1.0
    private var displayHeadroom: Float = 1.0
    private var zoom: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    private var zoomMode: ViewPreferences.ZoomMode = .fit
    /// 底部悬浮层（胶片条）的高度，视图坐标；fit 模式构图时为它让位。
    private var bottomInset: CGFloat = 0
    #if DEBUG
    private var didLogFirstDraw = false
    private var didLogFirstTextureDraw = false
    #endif

    private let toneMap: ToneMapPipeline

    init?(device: MTLDevice) {
        guard let commandQueue = device.makeCommandQueue() else {
            NSLog("[HDRViewer] Metal: 无法创建 command queue")
            return nil
        }

        guard let toneMap = ToneMapPipeline(device: device) else {
            return nil
        }

        self.device = device
        self.commandQueue = commandQueue
        self.toneMap = toneMap

        super.init()
    }

    func setDisplayHeadroom(_ headroom: Float) {
        displayHeadroom = max(headroom, 1.0)
    }

    func setZoomMode(_ mode: ViewPreferences.ZoomMode) {
        zoomMode = mode
        zoom = 1.0
        panOffset = .zero
    }

    /// 底部悬浮层高度变化时调用；draw 每帧重算 fit，无需额外失效逻辑。
    func setBottomInset(_ inset: CGFloat) {
        bottomInset = max(inset, 0)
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
    func setImage(_ image: CIImage, metadata: ImageMetadata, resetView: Bool = true) {
        imageHeadroom = max(metadata.contentHeadroom, 1.0)

        var ciImage = image
        if metadata.orientation != .up {
            ciImage = ciImage.oriented(forExifOrientation: Int32(metadata.orientation.rawValue))
        }

        let maxDimension: CGFloat = 8192
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return }

        let scale = min(1.0, maxDimension / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        // CIContext.render 通过 CIRenderDestination 写入纹理，usage 必须包含 .shaderWrite。
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            NSLog("[HDRViewer] Metal: 无法创建 \(width)x\(height) 纹理")
            return
        }

        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let translated = scaled.transformed(by: CGAffineTransform(
            translationX: -scaled.extent.minX,
            y: -scaled.extent.minY
        ))

        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        toneMap.ciContext.render(
            translated,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: bounds,
            colorSpace: toneMap.colorSpace
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        self.texture = texture
        self.imageSize = CGSize(width: width, height: height)
        if resetView { resetTransform() }
        NSLog("[HDRViewer] texture \(width)x\(height) headroom=\(imageHeadroom)")
    }

    func clear() {
        texture = nil
        imageSize = .zero
        imageHeadroom = 1.0
        resetTransform()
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
                let imageAspect = Float(imageSize.width / imageSize.height)
                let viewAspect = Float(drawableSize.width / drawableSize.height)

                switch zoomMode {
                case .fit:
                    // 完整放进「去掉底部胶片条后的可见区域」；inset 为 0 时
                    // 与整窗适配一致。inset 从视图坐标换算成 drawable 像素。
                    let insetPixels: Float
                    if bottomInset > 0, viewSize.height > 0 {
                        insetPixels = Float(bottomInset * drawableSize.height / viewSize.height)
                    } else {
                        insetPixels = 0
                    }
                    let mapping = Self.fitMapping(
                        imageSize: imageSize,
                        drawableSize: drawableSize,
                        bottomInsetPixels: insetPixels
                    )
                    fitScale = mapping.scale
                    fitVerticalShift = mapping.ndcShift
                case .fill:
                    // 铺满窗口：短边方向放大到裁切，长边方向保持 1
                    // 图更宽 → 高度方向需要放大 imageAspect/viewAspect 倍
                    if imageAspect > viewAspect {
                        fitScale.y = imageAspect / viewAspect
                    } else {
                        fitScale.x = viewAspect / imageAspect
                    }
                case .actual:
                    // 1:1 像素：纹理像素 / 视图像素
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
        }

        toneMap.encode(
            input: texture,
            output: drawable.texture,
            commandBuffer: commandBuffer,
            displayHeadroom: displayHeadroom,
            contentHeadroom: imageHeadroom,
            scale: scale,
            offset: offset,
            clearColor: view.clearColor
        )

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    /// fit 模式的构图数学：把图像完整放进「去掉底部悬浮层后的可见区域」。
    ///
    /// 返回相对整个 drawable 的缩放，以及把图像中心从整窗中心上移
    /// 半个 inset 的 NDC 垂直偏移。`bottomInsetPixels` 为 0 时与旧的
    /// 整窗适配公式完全一致。
    static func fitMapping(
        imageSize: CGSize,
        drawableSize: CGSize,
        bottomInsetPixels: Float
    ) -> (scale: SIMD2<Float>, ndcShift: Float) {
        let width = Float(drawableSize.width)
        let height = Float(drawableSize.height)
        guard width > 0, height > 0, imageSize.width > 0, imageSize.height > 0,
              height - bottomInsetPixels > 0
        else { return (SIMD2(1, 1), 0) }

        let imageAspect = Float(imageSize.width / imageSize.height)
        let effectiveHeight = height - bottomInsetPixels
        let effectiveAspect = width / effectiveHeight

        if imageAspect > effectiveAspect {
            // 图比可见区「更高」：宽度铺满，绘制高 = 宽/宽高比 ≤ 可见区高
            return (SIMD2(1, width / (imageAspect * height)), bottomInsetPixels / height)
        }
        // 图比可见区「更矮」：高度铺满可见区，宽度按宽高比收缩
        return (
            SIMD2(effectiveHeight * imageAspect / width, effectiveHeight / height),
            bottomInsetPixels / height
        )
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay(view.bounds)
    }
}
