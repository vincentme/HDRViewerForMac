import Foundation

extension Int {
    /// 把任意整数旋转换算到 0..<4；正数表示顺时针 90° 的次数。
    var normalizedQuarterTurns: Int {
        ((self % 4) + 4) % 4
    }
}
