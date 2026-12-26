import AppKit
import QuartzCore

/// A transparent overlay shared by the SceneKit and Metal views.
@MainActor final class RainLayer: NSView {
    private var raining = false
    private var level: Float = 0
    private var emitter: CALayer?
    private var audio: NSSound?
    private var generating = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(raining: Bool, volume: Double) {
        self.raining = raining
        level = volume.isFinite ? Float(min(1, max(0, volume))) : 0
        sync()
    }

    override func viewWillMove(toWindow next: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: nil, object: window)
            NotificationCenter.default.removeObserver(self, name: nil, object: NSApp)
        }
        stop()
        super.viewWillMove(toWindow: next)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didDeminiaturizeNotification] {
            center.addObserver(self, selector: #selector(reactivate(_:)), name: name, object: window)
        }
        for name in [NSWindow.didMiniaturizeNotification,
                     NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(deactivate(_:)), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(reactivate(_:)), name: NSApplication.didBecomeActiveNotification, object: NSApp)
        center.addObserver(self, selector: #selector(silence(_:)), name: NSApplication.didResignActiveNotification, object: NSApp)
        center.addObserver(self, selector: #selector(silence(_:)), name: NSWindow.didResignKeyNotification, object: window)
        sync()
    }

    override func viewDidHide() { super.viewDidHide(); stop() }
    override func viewDidUnhide() { super.viewDidUnhide(); sync() }
    override func layout() { super.layout(); sync() }

    @objc private func reactivate(_ notification: Notification) { sync() }
    @objc private func deactivate(_ notification: Notification) { stop() }
    @objc private func silence(_ notification: Notification) { audio?.stop() }

    private func stop() {
        emitter?.removeFromSuperlayer()
        emitter = nil
        if audio?.isPlaying == true { audio?.stop() }
    }

    private func sync() {
        guard raining, !isHiddenOrHasHiddenAncestor, let window, !window.isMiniaturized,
              bounds.width > 0, bounds.height > 0 else { stop(); return }
        updateDrops()
        // Other editors can be active beside Builder. Keep rain visible in
        // the canvas, mute on focus loss and pause animation when covered.
        let visible = window.occlusionState.contains(.visible)
        emitter?.speed = visible ? 1 : 0
        guard level > 0, visible, NSApp.isActive, window.isKeyWindow else { audio?.stop(); return }
        if let audio {
            audio.volume = level
            if !audio.isPlaying { audio.play() }
        } else if !generating {
            generating = true
            Task { [weak self] in
                let data = await Task.detached(priority: .utility) { RainAudio.wave() }.value
                guard let self, let sound = NSSound(data: data) else { return }
                sound.loops = true
                self.audio = sound
                self.sync()
            }
        }
    }

    private func updateDrops() {
        if emitter?.frame == bounds { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        emitter?.removeFromSuperlayer()
        let rain = CALayer()
        rain.frame = bounds
        rain.masksToBounds = true
        // Copies meet at exactly one tile interval, so drops continue through
        // the frame boundary without a timer or a redraw of scene geometry.
        let w = bounds.width, h = bounds.height
        let down: CGFloat = isFlipped ? 1 : -1
        for plane in 0..<3 {
            let path = CGMutablePath()
            let speed = [530.0,830.0,1200.0][plane]
            let count = Int(max(12, w*h / [6900.0,12200.0,19900.0][plane]))
            let slant = CGFloat(plane+2)*0.035
            for _ in 0..<count {
                let length = CGFloat.random(in: 8...14) * CGFloat(plane+2)*0.56
                let x = CGFloat.random(in: -5...(w + slant*h*2))
                let y = CGFloat.random(in: 0...h)
                for tile in -1...1 {
                    let a = CGPoint(x:x + CGFloat(tile)*h*slant, y:y - CGFloat(tile)*h*down)
                    path.move(to:a)
                    path.addLine(to:CGPoint(x:a.x - length*slant, y:a.y + length*down))
                }
            }
            let sheet = CAShapeLayer()
            sheet.frame = bounds
            sheet.path = path
            sheet.fillColor = nil
            sheet.strokeColor = CGColor(red:0.69,green:0.84,blue:1,alpha:[0.22,0.31,0.42][plane])
            sheet.lineWidth = [0.8,1.05,1.35][plane]
            sheet.contentsScale = window?.backingScaleFactor ?? 2
            rain.addSublayer(sheet)
            let fall = CABasicAnimation(keyPath:"position")
            fall.fromValue = NSValue(point:sheet.position)
            fall.toValue = NSValue(point:CGPoint(x:sheet.position.x - h*slant, y:sheet.position.y + h*down))
            fall.duration = Double(h)/speed
            fall.timingFunction = CAMediaTimingFunction(name:.linear)
            fall.repeatCount = .infinity
            sheet.add(fall,forKey:"fall")
        }
        layer?.addSublayer(rain)
        emitter = rain
    }
}

/// A seamless, locally generated PCM loop. Filtered noise provides the distant
/// rain, while independently timed short resonances model nearby impacts.
enum RainAudio {
    static func wave() -> Data {
        let rate = 24_000, count = 12 * rate, overlap = rate / 3
        var seed: UInt64 = 0x92d8c3bf
        func sample() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 32) / 4294967296
        }
        var bed = [Double](repeating: 0, count: count + overlap)
        var slow = 0.0, mid = 0.0, fast = 0.0
        for i in bed.indices {
            let noise = sample() * 2 - 1
            slow += 0.04 * (noise - slow)
            mid += 0.34 * (noise - mid)
            fast += 0.78 * (noise - fast)
            bed[i] = 0.24 * (mid - slow) + 0.052 * (fast - mid) + 0.12 * slow
        }
        for i in 0..<overlap {
            let blend = Double(i) / Double(overlap) * .pi / 2
            bed[i] = bed[i] * sin(blend) + bed[i + count] * cos(blend)
        }
        for _ in 0..<1700 {
            let start = Int(sample() * Double(count))
            let frequency = (450 + 3500 * sample()) * 2 * .pi / Double(rate)
            let falloff = 0.96 + 0.028 * sample()
            var amplitude = 0.015 + 0.085 * pow(sample(), 4)
            for j in 0..<740 {
                let tone = sin(frequency * Double(j) * (1 + 0.00028 * Double(j)))
                bed[(start + j) % count] += amplitude * (tone + 0.45 * (sample() - 0.5))
                amplitude *= falloff
            }
        }
        var data = Data()
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func number<T: FixedWidthInteger>(_ n: T) {
            withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + count * 2)); text("WAVEfmt "); number(UInt32(16))
        number(UInt16(1)); number(UInt16(1)); number(UInt32(rate)); number(UInt32(rate * 2))
        number(UInt16(2)); number(UInt16(16)); text("data"); number(UInt32(count * 2))
        let pcm = bed.prefix(count).map { Int16(clamping: Int($0 * 24576)).littleEndian }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
