import Foundation

typealias Payload = [String: Any]

func check(_ input: Payload?, forward: Double = 0, strafe: Double = 0, rise: Double = 0,
           dx: Double = 0, dy: Double = 0, dt: Double = 0.016) {
    guard let input else { fatalError("Missing flight step") }
    for (name, expected) in ["forward": forward, "strafe": strafe, "rise": rise, "dx": dx, "dy": dy, "dt": dt] {
        guard let actual = input[name] as? Double else { fatalError("Missing " + name) }
        precondition(abs(actual - expected) < 1e-8, name + " mismatch")
    }
}

var motion = FlightMotion(at: 0)
precondition(motion.sample(at: 0.016) == nil)
motion.key(13, pressed: true, at: 0.016)
motion.key(0, pressed: true, at: 0.016)
motion.key(49, pressed: true, at: 0.016)
check(motion.sample(at: 0.032), forward: 1, strafe: -1, rise: 1)
motion.key(1, pressed: true, at: 0.032)
motion.key(2, pressed: true, at: 0.032)
motion.shift(true, at: 0.032)
precondition(motion.sample(at: 0.048) == nil)
motion.key(13, pressed: false, at: 0.048)
motion.key(0, pressed: false, at: 0.048)
motion.key(49, pressed: false, at: 0.048)
motion.turn(dx: 8.5, dy: -6)
motion.turn(dx: -4, dy: 8)
check(motion.sample(at: 0.064), forward: -1, strafe: 1, rise: -1, dx: 4.5, dy: 2)
motion.key(1, pressed: false, at: 0.064)
motion.key(2, pressed: false, at: 0.064)
motion.shift(false, at: 0.064)
precondition(motion.sample(at: 0.080) == nil)
motion.key(13, pressed: true, at: 0.082)
motion.key(13, pressed: false, at: 0.086)
check(motion.sample(at: 0.096), forward: 0.25)
motion.turn(dx: .nan, dy: 22)
motion.turn(dx: 0, dy: .infinity)
motion.key(44, pressed: true, at: 0.099)
precondition(motion.sample(at: 0.112) == nil)
motion.shift(true, at: 0.112)
check(motion.sample(at: 1.4), rise: -1, dt: 0.05)
motion = FlightMotion(at: 1.4)
precondition(motion.sample(at: 1.416) == nil)
var absolute = FlightMotion(at: 0)
absolute.turn(dx: 0, dy: 0, location: CGPoint(x: 580, y: 120))
precondition(absolute.sample(at: 0.016) == nil)
absolute.turn(dx: 0, dy: 0, location: CGPoint(x: 600, y: 128))
check(absolute.sample(at: 0.032), dx: 20, dy: -8)
absolute.turn(dx: -10, dy: 0, location: CGPoint(x: 564, y: 116))
check(absolute.sample(at: 0.048), dx: -10)
absolute.anchor(at: CGPoint(x: 220, y: 540))
absolute.turn(dx: 0, dy: 0, location: CGPoint(x: 223, y: 536))
check(absolute.sample(at: 0.064), dx: 3, dy: 4)
absolute.anchor(at: nil)
absolute.turn(dx: 0, dy: 0, location: CGPoint(x: 20, y: 520))
precondition(absolute.sample(at: 0.080) == nil)
for rate in [30,60,120] {
    var total = 0.0
    var held = FlightMotion(at: 0)
    held.key(13, pressed: true, at: 0)
    for i in 1...rate {
        let sample = held.sample(at: Double(i) / Double(rate))!
        total += (sample["forward"] as! Double) * (sample["dt"] as! Double)
    }
    precondition(abs(total - 1.0) < 1e-8)
}
print("Flight inputs passed at 30, 60 and 120 Hz: all axes, cancellation, relative and absolute look, short taps, idle, stalls and restart")
