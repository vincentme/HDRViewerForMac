import Foundation

/// 逐帧播放状态机：只管「现在该显示第几帧、下一帧什么时候到」，
/// 不碰像素、不碰视图，便于单独测试。
final class AnimationPlayer {
    let animation: FrameAnimation

    private(set) var currentIndex: Int = 0
    private(set) var isPlaying = false
    var onFrameChange: ((Int) -> Void)?

    /// 用 DispatchSourceTimer 而不是 asyncAfter：后者的默认 leeway 会让 10 fps 的
    /// 动画每帧慢几毫秒，累积成肉眼可见的节奏偏慢。
    private var timer: DispatchSourceTimer?
    private var completedLoops = 0

    init(animation: FrameAnimation) {
        self.animation = animation
    }

    deinit {
        timer?.setEventHandler {}
        timer?.cancel()
    }

    var canPlay: Bool { animation.count > 1 }

    func play() {
        guard canPlay, !isPlaying else { return }
        isPlaying = true
        scheduleNext()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        cancelTimer()
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    /// 跳到指定帧（自动取模），播放中会按新帧的时长重新计时。
    func seek(to index: Int) {
        guard animation.count > 0 else { return }
        let count = animation.count
        let clamped = ((index % count) + count) % count
        guard clamped != currentIndex else { return }
        currentIndex = clamped
        onFrameChange?(clamped)
        if isPlaying { scheduleNext() }
    }

    /// 手动单步：暂停播放，再移动。`delta` 为 ±1 时表现成「上一帧/下一帧」。
    func step(by delta: Int) {
        pause()
        seek(to: currentIndex + delta)
    }

    private func scheduleNext() {
        cancelTimer()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + animation.delay(at: currentIndex), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, self.isPlaying else { return }
            self.timer = nil
            self.advance()
        }
        self.timer = timer
        timer.resume()
    }

    private func cancelTimer() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
    }

    private func advance() {
        let count = animation.count
        guard count > 1 else {
            pause()
            return
        }

        let next = currentIndex + 1
        if next >= count {
            completedLoops += 1
            // loopCount == 1 表示只播一遍
            if animation.loopCount > 0, completedLoops >= animation.loopCount {
                currentIndex = count - 1
                pause()
                return
            }
            currentIndex = 0
        } else {
            currentIndex = next
        }

        // 先排下一拍再通知：换帧里的解码/上传不应累加到播放节奏上。
        if isPlaying { scheduleNext() }
        onFrameChange?(currentIndex)
    }
}
