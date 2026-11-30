import Foundation

/// GPU 渲染与代理解码共用的尺寸上限。
enum RenderLimits {
    /// Metal 纹理长边上限；JXL/大图代理默认按这个值降采样。
    static let maxTextureDimension = 8192
}
