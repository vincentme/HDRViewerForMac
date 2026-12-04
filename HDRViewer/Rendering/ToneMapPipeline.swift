import Metal
import CoreImage
import CoreGraphics

/// tone mapping 的唯一实现：实时渲染与离线测试共用同一个 shader、同一套参数。
///
/// 曲线（亮度域，避免逐通道压缩导致高光偏色）：
/// ```
/// knee = 0.75 * displayHeadroom
/// mapped = knee + (displayHeadroom - knee) * tanh((luminance - knee) / (displayHeadroom - knee))
/// rgb *= mapped / luminance
/// ```
/// 内容 headroom ≤ 1.01 时整段跳过，SDR 内容在 HDR 屏上原样输出。
final class ToneMapPipeline {
    /// 内容 headroom 超过这个阈值才启用 tone mapping。
    static let toneMapThreshold: Float = 1.01
    /// 压缩起点占显示 headroom 的比例。
    static let kneeRatio: Float = 0.75

    let device: MTLDevice
    let pipelineState: MTLRenderPipelineState
    let ciContext: CIContext
    let colorSpace: CGColorSpace
    /// 没有生成 gain map 时绑定的 1×1 零纹理，避免 shader 采样 nil texture。
    private let fallbackGainTexture: MTLTexture

    init?(device: MTLDevice) {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vertexFunction = library.makeFunction(name: "vertex_main"),
              let fragmentFunction = library.makeFunction(name: "fragment_main")
        else {
            NSLog("[HDRViewer] Metal: shader 编译失败")
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].rgbBlendOperation = .add
        descriptor.colorAttachments[0].alphaBlendOperation = .add
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let pipelineState = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            NSLog("[HDRViewer] Metal: 无法创建 render pipeline")
            return nil
        }

        let gainDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: 1,
            height: 1,
            mipmapped: false
        )
        gainDescriptor.usage = .shaderRead
        guard let fallbackGainTexture = device.makeTexture(descriptor: gainDescriptor) else {
            return nil
        }
        var zero = Float16(0)
        fallbackGainTexture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &zero,
            bytesPerRow: MemoryLayout<Float16>.stride
        )

        self.device = device
        self.pipelineState = pipelineState
        self.colorSpace = colorSpace
        self.fallbackGainTexture = fallbackGainTexture
        self.ciContext = CIContext(mtlDevice: device, options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
            .cacheIntermediates: false
        ])
    }

    /// 是否启用 tone mapping（与 shader 的 `params.w` 判断保持一致）。
    static func isToneMappingEnabled(contentHeadroom: Float) -> Bool {
        contentHeadroom > toneMapThreshold
    }

    /// 把 `input` 经 tone mapping 铺满 `output`；`input` 为 nil 时只做清屏。
    ///
    /// - Parameters:
    ///   - scale: NDC 方向的画面缩放，1 表示铺满。
    ///   - offset: NDC 平移。
    func encode(
        input: MTLTexture?,
        output: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        displayHeadroom: Float,
        contentHeadroom: Float,
        gainMap: MTLTexture? = nil,
        gainScale: Float = 0,
        adjustments: ImageAdjustments = .identity,
        scale: SIMD2<Float> = SIMD2(1, 1),
        offset: SIMD2<Float> = SIMD2(0, 0),
        rotationQuarterTurns: Int = 0,
        clearColor: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    ) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = output
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = clearColor

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        if let input {
            draw(
                input: input,
                encoder: encoder,
                displayHeadroom: displayHeadroom,
                contentHeadroom: contentHeadroom,
                gainMap: gainMap,
                gainScale: gainScale,
                adjustments: adjustments,
                scale: scale,
                offset: offset,
                rotationQuarterTurns: rotationQuarterTurns,
                opacity: 1
            )
        }
        encoder.endEncoding()
    }

    /// 幻灯片过渡：先画上一张，再用透明度叠上当前张。
    /// 当前张的 scale / offset / opacity 已经由调用方按过渡效果算好。
    func encodeTransition(
        previous: MTLTexture,
        previousContentHeadroom: Float,
        previousGainMap: MTLTexture?,
        previousGainScale: Float,
        previousAdjustments: ImageAdjustments,
        previousScale: SIMD2<Float>,
        previousOffset: SIMD2<Float>,
        previousRotationQuarterTurns: Int,
        current: MTLTexture,
        currentContentHeadroom: Float,
        currentGainMap: MTLTexture?,
        currentGainScale: Float,
        currentAdjustments: ImageAdjustments,
        currentScale: SIMD2<Float>,
        currentOffset: SIMD2<Float>,
        currentRotationQuarterTurns: Int,
        currentOpacity: Float,
        output: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        displayHeadroom: Float,
        clearColor: MTLClearColor
    ) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = output
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = clearColor

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        draw(
            input: previous,
            encoder: encoder,
            displayHeadroom: displayHeadroom,
            contentHeadroom: previousContentHeadroom,
            gainMap: previousGainMap,
            gainScale: previousGainScale,
            adjustments: previousAdjustments,
            scale: previousScale,
            offset: previousOffset,
            rotationQuarterTurns: previousRotationQuarterTurns,
            opacity: 1
        )
        draw(
            input: current,
            encoder: encoder,
            displayHeadroom: displayHeadroom,
            contentHeadroom: currentContentHeadroom,
            gainMap: currentGainMap,
            gainScale: currentGainScale,
            adjustments: currentAdjustments,
            scale: currentScale,
            offset: currentOffset,
            rotationQuarterTurns: currentRotationQuarterTurns,
            opacity: min(max(currentOpacity, 0), 1)
        )
        encoder.endEncoding()
    }

    private func draw(
        input: MTLTexture,
        encoder: MTLRenderCommandEncoder,
        displayHeadroom: Float,
        contentHeadroom: Float,
        gainMap: MTLTexture?,
        gainScale: Float,
        adjustments: ImageAdjustments,
        scale: SIMD2<Float>,
        offset: SIMD2<Float>,
        rotationQuarterTurns: Int,
        opacity: Float
    ) {
        // params: xy = 画面缩放，z = 显示 headroom，w = 是否启用 tone mapping
        // transform: xy = NDC 平移
        var params = SIMD4<Float>(
            scale.x,
            scale.y,
            max(displayHeadroom, 1.0),
            Self.isToneMappingEnabled(contentHeadroom: contentHeadroom) ? 1.0 : 0.0
        )
        var transform = SIMD4<Float>(offset.x, offset.y, 0, 0)
        // x = gainScale（Qmax * strength）；y = 绘制透明度；z = 顺时针 90° 次数；w 预留。
        var gainParams = SIMD4<Float>(
            gainScale,
            opacity,
            Float(rotationQuarterTurns.normalizedQuarterTurns),
            0
        )
        // x = exposure EV，y = contrast，z = highlights，w = shadows。
        var adjustParams = SIMD4<Float>(
            adjustments.exposure,
            adjustments.contrast,
            adjustments.highlights,
            adjustments.shadows
        )
        // x = whites，y = blacks。
        var adjustParams2 = SIMD4<Float>(
            adjustments.whites,
            adjustments.blacks,
            0,
            0
        )

        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setVertexBytes(&transform, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentBytes(&gainParams, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        encoder.setFragmentBytes(&adjustParams, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.setFragmentBytes(&adjustParams2, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
        encoder.setFragmentTexture(input, index: 0)
        encoder.setFragmentTexture(gainMap ?? fallbackGainTexture, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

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
                                  texture2d<float> gainMap [[texture(1)]],
                                  constant float4 &params [[buffer(0)]],
                                  constant float4 &gainParams [[buffer(1)]],
                                  constant float4 &adjustParams [[buffer(2)]],
                                  constant float4 &adjustParams2 [[buffer(3)]]) {
        constexpr sampler imageSampler(coord::normalized, filter::linear, address::clamp_to_edge);
        float quarterTurns = gainParams.z;
        float2 uv = in.uv;
        if (quarterTurns > 2.5) {
            // 逆时针 90°。
            uv = float2(in.uv.y, 1.0 - in.uv.x);
        } else if (quarterTurns > 1.5) {
            uv = float2(1.0 - in.uv.x, 1.0 - in.uv.y);
        } else if (quarterTurns > 0.5) {
            // 顺时针 90°。
            uv = float2(1.0 - in.uv.y, in.uv.x);
        }
        float4 sample = image.sample(imageSampler, uv);
        float3 rgb = sample.rgb;

        rgb *= exp2(adjustParams.x);
        // 源图由 CIContext.render 写入 Metal 纹理时会上下翻转，而 gain map 是
        // 直接按 CGImage 顶部行上传的；gain map 采样必须再做一次 V 翻转。
        float gain = gainMap.sample(imageSampler, float2(uv.x, 1.0 - uv.y)).r;
        rgb *= exp2(gain * gainParams.x);

        // contrast 以 18% 灰为支点；高光/阴影/白点/黑点在亮度域做掩码，
        // 再整体乘回 RGB，避免偏色。顺序与 ImageAdjustments 保持一致。
        float sourceLuma = max(dot(rgb, float3(0.2627, 0.6780, 0.0593)), 1e-6);
        float contrastFactor = exp2(adjustParams.y * 0.6);
        float adjustedLuma = max(
            (sourceLuma - 0.18) * contrastFactor + 0.18,
            0.0
        );
        rgb *= adjustedLuma / sourceLuma;

        float luma = max(adjustedLuma, 1e-6);
        float shadowMask = 1.0 - smoothstep(0.0, 0.75, luma);
        float highlightMask = smoothstep(0.5, 1.5, luma);
        float whiteMask = smoothstep(0.75, 1.5, luma);
        float blackMask = 1.0 - smoothstep(0.0, 0.25, luma);
        float adjust = clamp(
            1.0
                + adjustParams.w * 0.5 * shadowMask
                + adjustParams.z * 0.5 * highlightMask
                + adjustParams2.x * 0.6 * whiteMask
                + adjustParams2.y * 0.6 * blackMask,
            0.1,
            4.0
        );
        rgb *= adjust;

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

        return float4(rgb, sample.a * gainParams.y);
    }
    """#
}
