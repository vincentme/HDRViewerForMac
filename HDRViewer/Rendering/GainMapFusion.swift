import Foundation
import CoreImage
import ImageIO
import Metal

/// ISO 21496-1 / Apple `HDRToneMap` 的增益图参数（headroom 与增益都以 log2 表示）。
struct GainMapMetadata: Equatable {
    var baseHeadroom: Float
    var alternateHeadroom: Float
    var gainMapMin: Float
    var gainMapMax: Float
    var gamma: Float
    var baseOffset: Float
    var alternateOffset: Float

    var baseHeadroomLinear: Float { exp2(baseHeadroom) }
    var alternateHeadroomLinear: Float { exp2(alternateHeadroom) }

    /// 从 ImageIO 返回的 `kCGImageAuxiliaryDataInfoMetadata` 解析。
    static func parse(_ metadata: CGImageMetadata) -> GainMapMetadata? {
        func number(_ path: String) -> Float? {
            guard let tag = CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString),
                  let text = CGImageMetadataTagCopyValue(tag) as? String
            else { return nil }
            return Float(text)
        }

        guard let baseHeadroom = number("HDRToneMap:BaseHeadroom"),
              let alternateHeadroom = number("HDRToneMap:AlternateHeadroom")
        else { return nil }

        var gainMapMin = baseHeadroom
        var gainMapMax = alternateHeadroom
        var gamma: Float = 1
        var baseOffset: Float = 0
        var alternateOffset: Float = 0

        if let channelTag = CGImageMetadataCopyTagWithPath(metadata, nil, "HDRToneMap:ChannelMetadata" as CFString),
           let raw = CGImageMetadataTagCopyValue(channelTag) {
            let values = channelValues(raw)
            gainMapMin = values["GainMapMin"] ?? gainMapMin
            gainMapMax = values["GainMapMax"] ?? gainMapMax
            gamma = values["Gamma"] ?? gamma
            baseOffset = values["BaseOffset"] ?? baseOffset
            alternateOffset = values["AlternateOffset"] ?? alternateOffset
        }

        guard gamma > 0, gainMapMax >= gainMapMin else { return nil }

        return GainMapMetadata(
            baseHeadroom: baseHeadroom,
            alternateHeadroom: alternateHeadroom,
            gainMapMin: gainMapMin,
            gainMapMax: gainMapMax,
            gamma: gamma,
            baseOffset: baseOffset,
            alternateOffset: alternateOffset
        )
    }

    /// `HDRToneMap:ChannelMetadata` 是「数组 -> tag -> 字典」的嵌套结构，需要走 CF API。
    private static func channelValues(_ raw: CFTypeRef) -> [String: Float] {
        guard CFGetTypeID(raw) == CFArrayGetTypeID() else { return [:] }
        let array = raw as! CFArray
        guard CFArrayGetCount(array) > 0,
              let elementPointer = CFArrayGetValueAtIndex(array, 0)
        else { return [:] }

        let element = Unmanaged<CGImageMetadataTag>.fromOpaque(elementPointer).takeUnretainedValue()
        guard let dictionaryValue = CGImageMetadataTagCopyValue(element),
              CFGetTypeID(dictionaryValue) == CFDictionaryGetTypeID()
        else { return [:] }

        let dictionary = dictionaryValue as! CFDictionary
        let count = CFDictionaryGetCount(dictionary)
        guard count > 0 else { return [:] }

        let keys = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: count)
        let values = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: count)
        defer {
            keys.deallocate()
            values.deallocate()
        }
        CFDictionaryGetKeysAndValues(dictionary, keys, values)

        var result: [String: Float] = [:]
        for index in 0..<count {
            guard let keyPointer = keys[index], let valuePointer = values[index] else { continue }
            let key = Unmanaged<CFString>.fromOpaque(keyPointer).takeUnretainedValue() as String

            let rawValue = Unmanaged<AnyObject>.fromOpaque(valuePointer).takeUnretainedValue()
            guard CFGetTypeID(rawValue) == CGImageMetadataTagGetTypeID() else { continue }

            let tag = Unmanaged<CGImageMetadataTag>.fromOpaque(valuePointer).takeUnretainedValue()
            guard let text = CGImageMetadataTagCopyValue(tag) as? String, let number = Float(text) else {
                continue
            }
            result[key] = number
        }
        return result
    }
}

/// ISO 21496-1 增益图自融合：HDR = max(0, (SDR + baseOffset) * recovery - alternateOffset)。
enum GainMapFusion {
    /// 融合后的线性亮度相对 SDR 的恢复系数。
    static func recovery(gain: Float, metadata: GainMapMetadata) -> Float {
        let clamped = min(max(gain, 0), 1)
        let shaped = powf(clamped, 1 / max(metadata.gamma, .leastNonzeroMagnitude))
        let logBoost = metadata.gainMapMin + (metadata.gainMapMax - metadata.gainMapMin) * shaped
        return exp2(logBoost)
    }

    /// 单通道融合结果，纯函数，便于 golden test。
    static func fusedValue(base: Float, gain: Float, metadata: GainMapMetadata) -> Float {
        let boost = recovery(gain: gain, metadata: metadata)
        return max(0, (base + metadata.baseOffset) * boost - metadata.alternateOffset)
    }

    /// 把增益图放大到基础图尺寸后在 GPU 上融合。
    static func apply(base: CIImage, gainMap: CIImage, metadata: GainMapMetadata) -> CIImage? {
        guard let kernel else { return nil }

        let baseExtent = base.extent
        let gainExtent = gainMap.extent
        guard baseExtent.width > 0, baseExtent.height > 0,
              gainExtent.width > 0, gainExtent.height > 0
        else { return nil }

        let scaledGain = gainMap.transformed(by: CGAffineTransform(
            scaleX: baseExtent.width / gainExtent.width,
            y: baseExtent.height / gainExtent.height
        ))

        return kernel.apply(extent: baseExtent, arguments: [
            base,
            scaledGain,
            metadata.gainMapMin,
            metadata.gainMapMax,
            metadata.gamma,
            metadata.baseOffset,
            metadata.alternateOffset
        ])
    }

    /// 工程没有 Metal Toolchain，无法产出 metallib，这里用 Core Image 内核语言在运行时编译。
    /// 编译失败必须留痕：否则 `apply` 只会返回 nil，表现为「静默回退 ImageIO」。
    private static let kernel: CIColorKernel? = {
        guard let kernel = CIColorKernel(source: kernelSource) else {
            NSLog("[HDRViewer] GainMapFusion 内核编译失败，增益图自融合会回退 ImageIO")
            return nil
        }
        return kernel
    }()

    private static let kernelSource = """
    kernel vec4 fuseGainMap(__sample base, __sample gain,
                            float gainMin, float gainMax, float gamma,
                            float baseOffset, float alternateOffset) {
        float g = clamp(gain.r, 0.0, 1.0);
        g = pow(g, 1.0 / max(gamma, 1e-6));
        float logBoost = mix(gainMin, gainMax, g);
        float recovery = exp2(logBoost);
        vec3 hdr = max(vec3(0.0), (base.rgb + baseOffset) * recovery - alternateOffset);
        return vec4(hdr, 1.0);
    }
    """
}
