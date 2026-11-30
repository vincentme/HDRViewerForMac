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

            if drawableSize.width > 0, drawableSize.height > 0,
               imageSize.width > 0, imageSize.height > 0 {
                let imageAspect = Float(imageSize.width / imageSize.height)
                let viewAspect = Float(drawableSize.width / drawableSize.height)

                switch zoomMode {
                case .fit:
                    // 完整放入窗口，较短的一边留边
                    if imageAspect > viewAspect {
                        fitScale.y = viewAspect / imageAspect
                    } else {
                        fitScale.x = imageAspect / viewAspect
                    }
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

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay(view.bounds)
    }
}
