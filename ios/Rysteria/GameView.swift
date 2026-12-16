import UIKit

/// Shows the frames of the game (a picture per frame, made by the game code with CoreGraphics) and
/// hands the touches over to it.
final class GameView: UIView {
    private var link: CADisplayLink?
    private var lastTime: CFTimeInterval = 0
    private var frames = 0
    private var touchIds: [UITouch: UInt8] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        layer.contentsGravity = .resize
        layer.isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private var pixelScale: CGFloat { window?.screen.scale ?? UIScreen.main.scale }

    @objc private func frame(_ link: CADisplayLink) {
        let scale = pixelScale
        let width = UInt32(max(1, (bounds.width * scale).rounded()))
        let height = UInt32(max(1, (bounds.height * scale).rounded()))
        var delta = Float(link.timestamp - lastTime)
        if lastTime == 0 || delta <= 0 { delta = 1.0 / 60 }
        lastTime = link.timestamp
        guard let pointer = rr_native_frame(delta, width, height, Float(scale)) else {
            NSLog("rysteria: no frame (%d x %d)", width, height)
            return
        }
        if frames < 3 { NSLog("rysteria: frame %d (%d x %d)", frames, width, height) }
        frames += 1
        let image = Unmanaged<CGImage>.fromOpaque(pointer).takeRetainedValue()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        CATransaction.commit()
    }

    #if DEBUG
    /// a way to press the game without a finger (the Simulator has no tap command): RYS_TAPS="seconds:x,y;seconds:x,y"
    /// in points, for tests
    func scheduleTestTaps() {
        guard let spec = ProcessInfo.processInfo.environment["RYS_TAPS"] else { return }
        for item in spec.split(separator: ";") {
            let parts = item.split(whereSeparator: { ":,".contains($0) }).compactMap { Double($0) }
            guard parts.count == 3 else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + parts[0]) { [weak self] in
                guard let self = self else { return }
                let scale = Float(self.pixelScale)
                rr_native_touch(Float(parts[1]) * scale, Float(parts[2]) * scale, 2, 0)
                rr_native_touch(Float(parts[1]) * scale, Float(parts[2]) * scale, 1, 0)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    rr_native_touch(Float(parts[1]) * scale, Float(parts[2]) * scale, 0, 0)
                }
            }
        }
    }
    #endif

    // ---- touches: the game wants pixels of its picture and a small number for every finger

    private func id(for touch: UITouch) -> UInt8 {
        if let known = touchIds[touch] { return known }
        var free: UInt8 = 0
        while touchIds.values.contains(free) { free += 1 }
        touchIds[touch] = free
        return free
    }

    private func send(_ touches: Set<UITouch>, state: UInt8) {
        let scale = pixelScale
        for touch in touches {
            let point = touch.location(in: self)
            rr_native_touch(Float(point.x * scale), Float(point.y * scale), state, id(for: touch))
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { send(touches, state: 1) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { send(touches, state: 2) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, state: 0)
        for touch in touches { touchIds[touch] = nil }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touchesEnded(touches, with: event) }
}
