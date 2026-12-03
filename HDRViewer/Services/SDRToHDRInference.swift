import Foundation
import CoreImage
import CoreGraphics
import CoreML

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
        completion: @escaping (Result<SDRToHDRGainMap, Error>) -> Void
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
    ) throws -> SDRToHDRGainMap {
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

        guard let contentImage = makeCGImage(
            from: normalized.transformed(by: CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale))),
            width: contentWidth,
            height: contentHeight,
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

        let input = try makeInput(
            contentImage: contentImage,
            contentWidth: contentWidth,
            contentHeight: contentHeight,
            conditionImage: conditionImage,
            conditionSize: conditionDimension,
            dimension: dimension
        )
        let featureProvider = try MLDictionaryFeatureProvider(dictionary: [
            "sdr_half": MLFeatureValue(multiArray: input.sdr),
            "cond": MLFeatureValue(multiArray: input.cond)
        ])
        let prediction = try model.prediction(from: featureProvider)
        guard let gain = prediction.featureValue(for: "gain")?.multiArrayValue else {
            throw SDRToHDRInferenceError.invalidOutput
        }

        let values = try makeGainData(
            gain,
            contentWidth: contentWidth,
            contentHeight: contentHeight
        )
        NSLog("[HDRViewer] GMNet gain \(contentWidth)x\(contentHeight) tier=\(dimension) qmax=\(qmax)")
        return SDRToHDRGainMap(
            width: contentWidth,
            height: contentHeight,
            data: values,
            qmax: qmax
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
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
    }

    private struct ModelInput {
        let sdr: MLMultiArray
        let cond: MLMultiArray
    }

    private static func makeInput(
        contentImage: CGImage,
        contentWidth: Int,
        contentHeight: Int,
        conditionImage: CGImage,
        conditionSize: Int,
        dimension: Int
    ) throws -> ModelInput {
        let sdr = try MLMultiArray(
            shape: [1, 3, dimension, dimension].map(NSNumber.init(value:)),
            dataType: .float32
        )
        let cond = try MLMultiArray(
            shape: [1, 3, conditionSize, conditionSize].map(NSNumber.init(value:)),
            dataType: .float32
        )

        try fill(
            sdr,
            from: contentImage,
            contentWidth: contentWidth,
            contentHeight: contentHeight,
            targetWidth: dimension,
            targetHeight: dimension
        )
        try fill(
            cond,
            from: conditionImage,
            contentWidth: conditionSize,
            contentHeight: conditionSize,
            targetWidth: conditionSize,
            targetHeight: conditionSize
        )
        return ModelInput(sdr: sdr, cond: cond)
    }

    private static func fill(
        _ array: MLMultiArray,
        from image: CGImage,
        contentWidth: Int,
        contentHeight: Int,
        targetWidth: Int,
        targetHeight: Int
    ) throws {
        guard let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data)
        else {
            throw SDRToHDRInferenceError.invalidImage
        }
        let bytesPerRow = image.bytesPerRow
        guard image.bitsPerPixel >= 24, CFDataGetLength(data) >= bytesPerRow * contentHeight else {
            throw SDRToHDRInferenceError.invalidImage
        }
        let bytesPerPixel = max(3, image.bitsPerPixel / 8)
        let planeSize = targetWidth * targetHeight
        let base = array.dataPointer.bindMemory(to: Float.self, capacity: planeSize * 3)

        for y in 0..<targetHeight {
            let sourceY = min(y, contentHeight - 1)
            let row = bytes.advanced(by: sourceY * bytesPerRow)
            for x in 0..<targetWidth {
                let sourceX = min(x, contentWidth - 1)
                let pixel = row.advanced(by: sourceX * bytesPerPixel)
                let index = y * targetWidth + x
                base[index] = Float(pixel[0]) / 255.0
                base[planeSize + index] = Float(pixel[1]) / 255.0
                base[planeSize * 2 + index] = Float(pixel[2]) / 255.0
            }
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
        let values: [Float]
        if gain.dataType == .float32 {
            let pointer = gain.dataPointer.bindMemory(to: Float.self, capacity: planeWidth * planeHeight)
            values = Array(UnsafeBufferPointer(start: pointer, count: planeWidth * planeHeight))
        } else {
            values = (0..<(planeWidth * planeHeight)).map {
                Float(truncating: gain[$0])
            }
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
