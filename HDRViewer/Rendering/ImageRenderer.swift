import MetalKit
import CoreImage

final class ImageRenderer: NSObject, MTKViewDelegate {
    private static let shaderSource = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut vertex_main(uint vertexID [[vertex_id]],
                                 constant float4 &params [[buffer(0)]],
                                 constant float4 &transform [[buffer(1)]]) {
        const float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        // CIContext.render 写入纹理时相对 CGImage 是上下翻转的，这里翻转 V 还原。
        const float2 uvs[4] = {
            float2(0.0, 0.0),
            float2(1.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 1.0)
        };

        VertexOut out;
        out.position = float4(positions[vertexID] * params.xy + transform.xy, 0.0, 1.0);
        out.uv = uvs[vertexID];
        return out;
    }

    inline float tanh_approx(float x) {
        float e = exp(-2.0 * x);
        return (1.0 - e) / (1.0 + e);
    }

    fragment float4 fragment_main(VertexOut in [[stage_in]],
                                  texture2d<float> image [[texture(0)]],
                                  constant float4 &params [[buffer(0)]]) {
        constexpr sampler imageSampler(coord::normalized, filter::linear, address::clamp_to_edge);
        float4 sample = image.sample(imageSampler, in.uv);
        float3 rgb = sample.rgb;

        bool toneMapEnabled = params.w > 0.5;
        float headroom = max(params.z, 1.0);

        if (toneMapEnabled) {
            // 亮度域 tone mapping，避免 RGB 逐通道压缩造成高光偏色。
            float luminance = dot(rgb, float3(0.2627, 0.6780, 0.0593));
            float knee = 0.75 * headroom;
            float mapped = luminance;

            if (luminance > knee) {
                mapped = knee + (headroom - knee) *
                         tanh_approx((luminance - knee) / max(headroom - knee, 1e-4));
            }

            float ratio = mapped / max(luminance, 1e-6);
            rgb *= ratio;
        }

        return float4(rgb, sample.a);
    }
    """#

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let colorSpace: CGColorSpace
    private let ciContext: CIContext

    private var texture: MTLTexture?
    private var imageSize: CGSize = .zero
    private var imageHeadroom: Float = 1.0
    private var displayHeadroom: Float = 1.0
    private var zoom: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    #if DEBUG
    private var didLogFirstDraw = false
    private var didLogFirstTextureDraw = false
    #endif

    init?(device: MTLDevice) {
        guard let commandQueue = device.makeCommandQueue() else {
            NSLog("[HDRViewer] Metal: 无法创建 command queue")
            return nil
        }

        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil) else {
            NSLog("[HDRViewer] Metal: shader 编译失败")
            return nil
        }

        guard let vertexFunction = library.makeFunction(name: "vertex_main"),
              let fragmentFunction = library.makeFunction(name: "fragment_main") else {
            NSLog("[HDRViewer] Metal: 找不到 shader 函数")
            return nil
        }

        guard let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) else {
            NSLog("[HDRViewer] Metal: 无法创建 BT.2020 色彩空间")
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }

        self.device = device
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        self.colorSpace = colorSpace
        self.ciContext = CIContext(mtlDevice: device, options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
            .cacheIntermediates: false
        ])

        super.init()
    }

    func setDisplayHeadroom(_ headroom: Float) {
        displayHeadroom = max(headroom, 1.0)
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
        ciContext.render(
            translated,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: bounds,
            colorSpace: colorSpace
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
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            return
        }

        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        descriptor.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            commandBuffer.commit()
            return
        }

        if let texture {
            let drawableSize = view.drawableSize
            let viewSize = view.bounds.size
            var fitScale = SIMD2<Float>(1, 1)

            if drawableSize.width > 0, drawableSize.height > 0,
               imageSize.width > 0, imageSize.height > 0 {
                let imageAspect = Float(imageSize.width / imageSize.height)
                let viewAspect = Float(drawableSize.width / drawableSize.height)

                if imageAspect > viewAspect {
                    fitScale.y = viewAspect / imageAspect
                } else {
                    fitScale.x = imageAspect / viewAspect
                }
            }

            let zoomScale = Float(zoom)
            let scale = SIMD2<Float>(
                fitScale.x * zoomScale,
                fitScale.y * zoomScale
            )
            let offsetX = viewSize.width > 0 ? Float(panOffset.x / viewSize.width * 2.0) : 0
            let offsetY = viewSize.height > 0 ? Float(panOffset.y / viewSize.height * 2.0) : 0

            // params: xy = 画面缩放，z = 显示 headroom，w = 是否启用 tone mapping
            // transform: xy = NDC 平移
            var params = SIMD4<Float>(
                scale.x,
                scale.y,
                displayHeadroom,
                imageHeadroom > 1.01 ? 1.0 : 0.0
            )
            var transform = SIMD4<Float>(offsetX, offsetY, 0, 0)

            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setVertexBytes(&transform, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay(view.bounds)
    }
}
