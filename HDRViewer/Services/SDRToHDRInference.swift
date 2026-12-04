import Foundation
import CoreImage
import CoreGraphics
import CoreML
import Accelerate

enum SDRToHDRInferenceError: LocalizedError {
    case modelUnavailable
    case invalidImage
    case invalidOutput

    var errorDescription: String? {
        switch self {
        case .modelUnavailable:
            return L10n.t("找不到 GMNet Core ML 模型", "GMNet Core ML model not found")
        case .invalidImage:
            return L10n.t("无法准备 SDR→HDR 输入", "Could not prepare SDR→HDR input")
        case .invalidOutput:
            return L10n.t("GMNet 输出格式不正确", "GMNet returned an invalid result")
        }
    }
}

struct SDRToHDRGainMap {
    let width: Int
    let height: Int
    /// Row-major Float16，top-down。
    let data: Data
    let qmax: Float
}

/// 一次 GMNet 推理的分阶段耗时；缓存命中时随 gain map 一起返回首次结果。
struct SDRToHDRInferenceMetrics {
    let tier: Int
    let imageWidth: Int
    let imageHeight: Int
    let contentWidth: Int
    let contentHeight: Int
    /// CI 渲染出模型 content / condition 输入。
    let renderDuration: TimeInterval
    /// 把 CGImage 展开成 MLMultiArray。
    let fillDuration: TimeInterval
    /// Core ML prediction。
    let predictionDuration: TimeInterval
    /// 输出 gain map 转 Float16 并裁回内容尺寸。
    let postprocessDuration: TimeInterval
    /// 从推理线程开始到结果准备好；不含排队和主线程回调。
    let totalDuration: TimeInterval
}

struct SDRToHDRInferenceResult {
    let gainMap: SDRToHDRGainMap
    let metrics: SDRToHDRInferenceMetrics
}

/// GMNet 的 Core ML 封装。
///
/// 模型有两档固定形状：2048×2048 和 1024×1024，均为 float32。
/// 长边 ≤2048 的图在半尺寸下内容不超过 1024，走 1024 档（内容分辨率相同、
/// 算力约为 1/4）；更大的图走 2048 档。内容按长边缩放后放在输入左上角，
/// 多余区域用边缘复制填充，输出裁回内容尺寸后交给 Metal。
final class SDRToHDRInference {
    enum Priority {
        case user
        case prefetch
    }

    static let qmax: Float = log2(1015.0 / 203.0)
    static let inputDimension = 2048
    static let smallInputDimension = 1024
    static let conditionDimension = 256

    private let models: [Int: MLModel]
    private let ciContext: CIContext
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private let userQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.sdr2hdr.user",
        qos: .userInitiated
    )
    private let prefetchQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.sdr2hdr.prefetch",
        qos: .utility
    )

    init() {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all

        var loaded: [Int: MLModel] = [:]
        for (dimension, name) in [
            (Self.smallInputDimension, "GMNet1024"),
            (Self.inputDimension, "GMNet"),
        ] {
            if let model = Self.loadModel(named: name, configuration: configuration) {
                loaded[dimension] = model
            }
        }
        models = loaded
        ciContext = CIContext(options: [
            .workingColorSpace: sRGB,
            .outputColorSpace: sRGB,
            .cacheIntermediates: false
        ])
    }

    private static func loadModel(
        named name: String,
        configuration: MLModelConfiguration
    ) -> MLModel? {
        for ext in ["mlmodelc", "mlpackage"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
                continue
            }
            do {
                let model = try MLModel(contentsOf: url, configuration: configuration)
                NSLog("[HDRViewer] GMNet model loaded from \(url.lastPathComponent)")
                return model
            } catch {
                NSLog("[HDRViewer] GMNet model load failed \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return nil
    }

    var isAvailable: Bool { !models.isEmpty }

    /// 缺档时回退到另一档，保证至少能出结果。
    private func model(for dimension: Int) -> MLModel? {
        models[dimension] ?? models[Self.inputDimension] ?? models[Self.smallInputDimension]
    }

    private func dimension(for extent: CGRect) -> Int {
        let longEdge = max(extent.width, extent.height)
        if longEdge <= CGFloat(Self.inputDimension), models[Self.smallInputDimension] != nil {
            return Self.smallInputDimension
        }
        return models[Self.inputDimension] != nil ? Self.inputDimension : Self.smallInputDimension
    }

    func infer(
        image: CIImage,
        orientation: CGImagePropertyOrientation,
        priority: Priority = .user,
        completion: @escaping (Result<SDRToHDRInferenceResult, Error>) -> Void
    ) {
        let dimension = dimension(for: image.extent)
        guard let model = model(for: dimension) else {
            completion(.failure(SDRToHDRInferenceError.modelUnavailable))
            return
        }

        let queue = priority == .user ? userQueue : prefetchQueue
        queue.async { [ciContext] in
            do {
                let result = try Self.run(
                    model: model,
                    dimension: dimension,
                    image: image,
                    orientation: orientation,
                    ciContext: ciContext
                )
                DispatchQueue.main.async {
                    completion(.success(result))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    private static func run(
        model: MLModel,
        dimension: Int,
        image: CIImage,
        orientation: CGImagePropertyOrientation,
        ciContext: CIContext
    ) throws -> SDRToHDRInferenceResult {
        let startedAt = CFAbsoluteTimeGetCurrent()
        // 与 ImageRenderer 的纹理方向保持一致：先应用 EXIF 方向，再把 extent 归零。
        let oriented = image.oriented(forExifOrientation: Int32(orientation.rawValue))
        let extent = oriented.extent
        guard extent.width >= 2, extent.height >= 2 else {
            throw SDRToHDRInferenceError.invalidImage
        }
        let normalized = oriented.transformed(by: CGAffineTransform(
            translationX: -extent.minX,
            y: -extent.minY
        ))

        let scale = min(0.5, Double(dimension) / Double(max(extent.width, extent.height)))
        let contentWidth = max(4, Int((extent.width * scale).rounded()))
        let contentHeight = max(4, Int((extent.height * scale).rounded()))

        let renderStart = CFAbsoluteTimeGetCurrent()
        guard let contentImage = makePaddedContentImage(
            from: normalized,
            scale: scale,
            contentHeight: contentHeight,
            dimension: dimension,
            context: ciContext
        ), let conditionImage = makeCGImage(
            from: normalized.transformed(by: CGAffineTransform(
                scaleX: CGFloat(conditionDimension) / extent.width,
                y: CGFloat(conditionDimension) / extent.height
            )),
            width: conditionDimension,
            height: conditionDimension,
            context: ciContext
        ) else {
            throw SDRToHDRInferenceError.invalidImage
        }
        let renderDuration = CFAbsoluteTimeGetCurrent() - renderStart

        let fillStart = CFAbsoluteTimeGetCurrent()
        let input = try makeInput(
            contentImage: contentImage,
            conditionImage: conditionImage,
            dimension: dimension
        )
        let fillDuration = CFAbsoluteTimeGetCurrent() - fillStart

        let featureProvider = try MLDictionaryFeatureProvider(dictionary: [
            "sdr_half": MLFeatureValue(multiArray: input.sdr),
            "cond": MLFeatureValue(multiArray: input.cond)
        ])
        let predictionStart = CFAbsoluteTimeGetCurrent()
        let prediction = try model.prediction(from: featureProvider)
        let predictionDuration = CFAbsoluteTimeGetCurrent() - predictionStart
        guard let gain = prediction.featureValue(for: "gain")?.multiArrayValue else {
            throw SDRToHDRInferenceError.invalidOutput
        }

        let postprocessStart = CFAbsoluteTimeGetCurrent()
        let values = try makeGainData(
            gain,
            contentWidth: contentWidth,
            contentHeight: contentHeight
        )
        let postprocessDuration = CFAbsoluteTimeGetCurrent() - postprocessStart
        let totalDuration = CFAbsoluteTimeGetCurrent() - startedAt

        let metrics = SDRToHDRInferenceMetrics(
            tier: dimension,
            imageWidth: Int(extent.width.rounded()),
            imageHeight: Int(extent.height.rounded()),
            contentWidth: contentWidth,
            contentHeight: contentHeight,
            renderDuration: renderDuration,
            fillDuration: fillDuration,
            predictionDuration: predictionDuration,
            postprocessDuration: postprocessDuration,
            totalDuration: totalDuration
        )
        NSLog(
            "[HDRViewer] GMNet gain %dx%d tier=%d qmax=%f total=%.3fs render=%.3fs fill=%.3fs predict=%.3fs post=%.3fs",
            contentWidth,
            contentHeight,
            dimension,
            qmax,
            totalDuration,
            renderDuration,
            fillDuration,
            predictionDuration,
            postprocessDuration
        )
        return SDRToHDRInferenceResult(
            gainMap: SDRToHDRGainMap(
                width: contentWidth,
                height: contentHeight,
                data: values,
                qmax: qmax
            ),
            metrics: metrics
        )
    }

    private static func makeCGImage(
        from image: CIImage,
        width: Int,
        height: Int,
        context: CIContext
    ) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        return context.createCGImage(
            image,
            from: bounds,
            format: .ARGB8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
    }

    /// 把按比例缩放后的内容放到输入左上角、其余区域边缘复制，
    /// 直接渲染成模型输入的方形 ARGB8 图，避免 CPU 逐像素补边。
    private static func makePaddedContentImage(
        from normalized: CIImage,
        scale: Double,
        contentHeight: Int,
        dimension: Int,
        context: CIContext
    ) -> CGImage? {
        let scaled = normalized.transformed(by: CGAffineTransform(
            scaleX: CGFloat(scale),
            y: CGFloat(scale)
        ))
        // CI 坐标原点在左下；向上平移让内容贴住输入顶部。
        let placed = scaled.transformed(by: CGAffineTransform(
            translationX: 0,
            y: CGFloat(dimension - contentHeight)
        ))
        let square = placed
            .clampedToExtent()
            .cropped(to: CGRect(x: 0, y: 0, width: dimension, height: dimension))
        return context.createCGImage(
            square,
            from: square.extent,
            format: .ARGB8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
    }

    private struct ModelInput {
        let sdr: MLMultiArray
        let cond: MLMultiArray
    }

    private static func makeInput(
        contentImage: CGImage,
        conditionImage: CGImage,
        dimension: Int
    ) throws -> ModelInput {
        let sdr = try MLMultiArray(
            shape: [1, 3, dimension, dimension].map(NSNumber.init(value:)),
            dataType: .float32
        )
        let cond = try MLMultiArray(
            shape: [1, 3, conditionDimension, conditionDimension].map(NSNumber.init(value:)),
            dataType: .float32
        )

        try fill(sdr, from: contentImage, width: dimension, height: dimension)
        try fill(
            cond,
            from: conditionImage,
            width: conditionDimension,
            height: conditionDimension
        )
        return ModelInput(sdr: sdr, cond: cond)
    }

    /// ARGB8888 → 三个 planar float 通道；比逐像素 Swift 循环快一个数量级。
    private static func fill(
        _ array: MLMultiArray,
        from image: CGImage,
        width: Int,
        height: Int
    ) throws {
        guard let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data),
              image.bitsPerPixel == 32,
              image.bytesPerRow >= width * 4,
              CFDataGetLength(data) >= image.bytesPerRow * height
        else {
            throw SDRToHDRInferenceError.invalidImage
        }

        let strides = array.strides.map(\.intValue)
        guard strides.count >= 3,
              strides[1] >= width * height,
              strides[2] >= width
        else {
            throw SDRToHDRInferenceError.invalidImage
        }
        let planeStride = strides[1]
        let rowStride = strides[2]
        let base = array.dataPointer.bindMemory(to: Float.self, capacity: planeStride * 3)
        let alpha = UnsafeMutablePointer<Float>.allocate(capacity: width * height)
        defer { alpha.deallocate() }

        var source = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: bytes),
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: image.bytesPerRow
        )
        var alphaPlane = vImage_Buffer(
            data: alpha,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width * MemoryLayout<Float>.stride
        )
        var red = vImage_Buffer(
            data: base,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: rowStride * MemoryLayout<Float>.stride
        )
        var green = vImage_Buffer(
            data: base.advanced(by: planeStride),
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: rowStride * MemoryLayout<Float>.stride
        )
        var blue = vImage_Buffer(
            data: base.advanced(by: planeStride * 2),
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: rowStride * MemoryLayout<Float>.stride
        )
        let maxFloat: [Float] = [1, 1, 1, 1]
        let minFloat: [Float] = [0, 0, 0, 0]
        let error = maxFloat.withUnsafeBufferPointer { maxPointer in
            minFloat.withUnsafeBufferPointer { minPointer in
                vImageConvert_ARGB8888toPlanarF(
                    &source,
                    &alphaPlane,
                    &red,
                    &green,
                    &blue,
                    maxPointer.baseAddress,
                    minPointer.baseAddress,
                    vImage_Flags(kvImageNoFlags)
                )
            }
        }
        guard error == kvImageNoError else {
            throw SDRToHDRInferenceError.invalidImage
        }
    }

    private static func makeGainData(
        _ gain: MLMultiArray,
        contentWidth: Int,
        contentHeight: Int
    ) throws -> Data {
        let shape = gain.shape.map(\.intValue)
        guard shape.count >= 4,
              shape[0] >= 1,
              shape[1] >= 1,
              shape[2] >= contentHeight,
              shape[3] >= contentWidth
        else {
            throw SDRToHDRInferenceError.invalidOutput
        }
        let planeWidth = shape[3]
        let planeHeight = shape[2]

        if gain.dataType == .float32 {
            let strides = gain.strides.map(\.intValue)
            guard strides.count >= 3, strides[2] >= contentWidth else {
                throw SDRToHDRInferenceError.invalidOutput
            }
            let rowStride = strides[2]
            var source = vImage_Buffer(
                data: gain.dataPointer,
                height: vImagePixelCount(contentHeight),
                width: vImagePixelCount(contentWidth),
                rowBytes: rowStride * MemoryLayout<Float>.stride
            )
            var clamped = [Float](repeating: 0, count: contentWidth * contentHeight)
            let clipError = clamped.withUnsafeMutableBytes { raw -> vImage_Error in
                var destination = vImage_Buffer(
                    data: raw.baseAddress,
                    height: vImagePixelCount(contentHeight),
                    width: vImagePixelCount(contentWidth),
                    rowBytes: contentWidth * MemoryLayout<Float>.stride
                )
                return vImageClip_PlanarF(
                    &source,
                    &destination,
                    1.0,
                    0.0,
                    vImage_Flags(kvImageNoFlags)
                )
            }
            guard clipError == kvImageNoError else {
                throw SDRToHDRInferenceError.invalidOutput
            }

            var result = [UInt16](repeating: 0, count: contentWidth * contentHeight)
            let convertError = result.withUnsafeMutableBytes { resultRaw in
                clamped.withUnsafeBytes { clampedRaw -> vImage_Error in
                    var clampedSource = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: clampedRaw.baseAddress),
                        height: vImagePixelCount(contentHeight),
                        width: vImagePixelCount(contentWidth),
                        rowBytes: contentWidth * MemoryLayout<Float>.stride
                    )
                    var destination = vImage_Buffer(
                        data: resultRaw.baseAddress,
                        height: vImagePixelCount(contentHeight),
                        width: vImagePixelCount(contentWidth),
                        rowBytes: contentWidth * MemoryLayout<UInt16>.stride
                    )
                    return vImageConvert_PlanarFtoPlanar16F(
                        &clampedSource,
                        &destination,
                        vImage_Flags(kvImageNoFlags)
                    )
                }
            }
            guard convertError == kvImageNoError else {
                throw SDRToHDRInferenceError.invalidOutput
            }
            return result.withUnsafeBufferPointer { buffer in
                Data(buffer: buffer)
            }
        }

        // 非 float32 输出（当前模型不会走到）保持逐元素回退。
        let values = (0..<(planeWidth * planeHeight)).map {
            Float(truncating: gain[$0])
        }
        var result = [UInt16](repeating: 0, count: contentWidth * contentHeight)
        for y in 0..<contentHeight {
            for x in 0..<contentWidth {
                let value = min(max(values[y * planeWidth + x], 0), 1)
                result[y * contentWidth + x] = Float16(value).bitPattern
            }
        }
        return result.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }
    }
}
