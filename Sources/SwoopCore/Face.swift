import Foundation

/// Swoop's character: the soft five-lobed Twist with two eyes. This is its mind and its muscles, with no drawing:
/// moods from what is happening, and a pose that springs toward each mood's targets, so every change (a glance, a
/// blink, a hop, falling asleep) starts from where it is and never jumps. The app draws the pose (`FaceShape`).
public enum Mood: String, Sendable {
    case awake       // listening on, nothing said for a moment: blinks, glances about, follows the pointer
    case listening   // you are talking: wide eyes, looks around, tilts its head, swells with your voice
    case thinking    // a request is running: eyes up to one side, the lobes turn
    case happy       // "thank you": smiling eyes and a springy hop
    case sleeping    // nothing said for a while, or Swoop is off: eyes close, slow deep breaths
}

/// One frame of the character. Unit coordinates: the body's radius is 1.
public struct FacePose: Equatable, Sendable {
    public var gazeX = 0.0, gazeY = 0.0     // where the eyes look, -1...1
    public var open = 1.0                    // eyelids: 1 open, 0 shut
    public var smile = 0.0                   // 1: the eyes are happy arcs
    public var tilt = 0.0                    // body rotation, radians (positive: counter-clockwise)
    public var stretchY = 1.0                // squash and stretch, about the bottom of the body
    public var lift = 0.0                    // hop height, body radii
    public var spin = 0.0                    // the lobes' turn, radians (the face stays upright)
    public var dim = 0.0                     // 1: asleep, the light goes down
    public var zz = 0.0                      // 0...1 how much "z" floats up, and `zzPhase` where it is
    public var zzPhase = 0.0
    public init() {}
}

/// A spring in Apple's terms: `response` seconds to get there, `damping` 1 = no overshoot.
public struct Spring: Sendable {
    public var value: Double, velocity = 0.0, target: Double
    public var response: Double, damping: Double
    public init(_ v: Double, response: Double, damping: Double = 1) { value = v; target = v; self.response = response; self.damping = damping }
    public mutating func step(_ dt: Double) {
        // Small fixed sub-steps keep a stiff spring steady at any frame rate.
        let k = pow(2 * .pi / response, 2), c = 4 * .pi * damping / response
        var left = dt
        while left > 0 {
            let h = min(left, 1.0 / 240)
            velocity += (-k * (value - target) - c * velocity) * h
            value += velocity * h
            left -= h
        }
    }
    public var settled: Bool { abs(value - target) < 0.002 && abs(velocity) < 0.01 }
}

public final class Face {
    /// No blinks, glances or breathing: only mood changes move it (the Dock icon, which should not keep redrawing).
    public var calm: Bool
    public var reduceMotion: Bool
    /// Seconds of quiet before it falls asleep.
    public var sleepAfter = 10.0
    public private(set) var mood: Mood = .awake
    public private(set) var time = 0.0

    private var gazeX = Spring(0, response: 0.14), gazeY = Spring(0, response: 0.14)
    private var open = Spring(1, response: 0.22), blink = Spring(1, response: 0.05)
    private var smile = Spring(0, response: 0.22)
    private var tilt = Spring(0, response: 0.55)
    private var lift = Spring(0, response: 0.42, damping: 0.5)        // hops bounce a little
    private var spinSpeed = Spring(0.06, response: 0.7)
    private var dim = Spring(0, response: 0.9), zz = Spring(0, response: 0.6)
    private var spin = 0.3
    private var zzPhase = 0.0
    private var quiet = 0.0
    private var happyUntil = -1.0, happyFrom = -10.0
    private var forcedAsleep = false
    private var nextBlink = 2.0, blinkEnd = -1.0
    private var nextGlance = 1.0, nextTilt = 1.0, tiltSide = 1.0
    private var rng: UInt64

    public init(calm: Bool = false, reduceMotion: Bool = false, seed: UInt64 = 0x5EED) {
        self.calm = calm
        self.reduceMotion = reduceMotion
        rng = seed
    }

    private func random(_ a: Double, _ b: Double) -> Double {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return a + (b - a) * Double(rng >> 11) / Double(1 << 53)
    }

    /// "Thank you", "nice work": smiling eyes and a hop for a moment, then back to what it was doing.
    public func cheer() {
        quiet = 0
        happyFrom = time
        happyUntil = time + 1.7
        if !reduceMotion { lift.velocity += 2.4 }          // the hop
    }

    /// Swoop turned off (asleep) or on (it wakes).
    public func setAsleep(_ on: Bool) {
        forcedAsleep = on
        if !on { quiet = 0 }
    }

    /// Advances `dt` seconds. `speaking`: you are talking now (with `level` 0...1); `working`: a request runs;
    /// `pointer`: direction to the mouse from the face, when it moved recently.
    @discardableResult
    public func step(_ dt: Double, speaking: Bool = false, level: Double = 0, working: Bool = false,
                     pointer: (x: Double, y: Double)? = nil) -> FacePose {
        time += dt
        quiet = speaking || working ? 0 : quiet + dt
        let was = mood
        if time < happyUntil { mood = .happy }
        else if forcedAsleep { mood = .sleeping }
        else if working { mood = .thinking }
        else if speaking { mood = .listening }
        else if quiet >= sleepAfter { mood = .sleeping }
        else { mood = .awake }
        if was == .sleeping && mood != .sleeping { wake() }
        target(level: level, pointer: pointer)
        gazeX.step(dt); gazeY.step(dt); open.step(dt); blink.step(dt); smile.step(dt); tilt.step(dt)
        lift.step(dt); spinSpeed.step(dt); dim.step(dt); zz.step(dt)
        if !reduceMotion { spin += spinSpeed.value * dt }
        zzPhase += dt / 2.6
        return pose(level: level)
    }

    /// Eyes pop open, a small start, a blink: it heard you.
    private func wake() {
        open.response = 0.16; open.damping = 0.62
        if !reduceMotion { lift.velocity += 1.2 }
        nextBlink = time + 0.35
    }

    private func target(level: Double, pointer: (x: Double, y: Double)?) {
        let t = time
        // Eyelids: falling asleep is slow; everything else quick.
        if mood == .sleeping { open.response = 1.1; open.damping = 1 }
        else if open.damping == 1 { open.response = 0.22 }
        if open.damping < 1 && abs(open.value - 1) < 0.03 && abs(open.velocity) < 0.2 { open.damping = 1; open.response = 0.22 }

        // Blinks while awake (not in calm mode).
        if !calm && mood != .sleeping && mood != .happy {
            if t >= nextBlink { blinkEnd = t + 0.07; nextBlink = t + random(2.4, 5.6) }
            blink.target = t < blinkEnd ? 0 : 1
        } else { blink.target = 1 }

        switch mood {
        case .awake:
            open.target = 1; smile.target = 0; dim.target = 0; zz.target = 0
            spinSpeed.target = 0.06
            if calm { gazeX.target = 0; gazeY.target = 0; tilt.target = 0 }
            else if let p = pointer {
                // It looks at your pointer.
                gazeX.target = max(-1, min(1, p.x)) * 0.7; gazeY.target = max(-1, min(1, p.y)) * 0.6
                tilt.target = -gazeX.target * 0.08
            } else if t >= nextGlance {
                gazeX.target = random(-0.55, 0.55); gazeY.target = random(-0.35, 0.4)
                tilt.target = random(-0.05, 0.05)
                nextGlance = t + random(1.4, 3.4)
            }
        case .listening:
            open.target = 1.06; smile.target = 0; dim.target = 0; zz.target = 0
            spinSpeed.target = 0.14 + 0.5 * level
            if calm { gazeX.target = 0; gazeY.target = 0.1; tilt.target = 0.06 }
            else {
                // Looks around while you talk, and tilts its head one way, then the other.
                if t >= nextGlance {
                    gazeX.target = random(-0.8, 0.8); gazeY.target = random(-0.3, 0.55)
                    nextGlance = t + random(0.45, 1.1)
                }
                if t >= nextTilt { tiltSide = -tiltSide; tilt.target = tiltSide * random(0.07, 0.13); nextTilt = t + random(1.1, 1.9) }
            }
        case .thinking:
            open.target = 0.78; smile.target = 0; dim.target = 0; zz.target = 0
            spinSpeed.target = reduceMotion ? 0 : 0.75
            // Eyes up to one side, drifting slowly across: "hmm".
            gazeX.target = calm ? 0.5 : 0.25 + 0.45 * sin(t * 0.9)
            gazeY.target = 0.62
            tilt.target = 0.1
        case .happy:
            open.target = 1; smile.target = 1; dim.target = 0; zz.target = 0
            gazeX.target = 0; gazeY.target = 0.15
            spinSpeed.target = 0.06
            // A quick happy wiggle that settles.
            let s = t - happyFrom
            tilt.target = reduceMotion ? 0 : 0.16 * sin(s * 11) * exp(-s * 2.6)
        case .sleeping:
            open.target = 0; smile.target = 0; dim.target = 1; zz.target = calm ? 0 : 1
            gazeX.target = 0; gazeY.target = -0.35
            tilt.target = reduceMotion ? 0 : -0.12
            spinSpeed.target = 0
        }
    }

    private func pose(level: Double) -> FacePose {
        var p = FacePose()
        p.gazeX = gazeX.value; p.gazeY = gazeY.value
        p.open = max(0, min(1.1, open.value * blink.value))
        p.smile = max(0, min(1, smile.value))
        p.tilt = tilt.value
        p.lift = max(-0.05, lift.value)
        p.spin = spin
        p.dim = max(0, min(1, dim.value))
        p.zz = max(0, min(1, zz.value)); p.zzPhase = zzPhase.truncatingRemainder(dividingBy: 1)
        // Breathing (slow and deep asleep), a swell with your voice, and stretch while it hops.
        let asleep = p.dim
        let period = 3.4 + 1.4 * asleep, depth = calm ? 0 : (0.012 + 0.03 * asleep)
        let breath = reduceMotion ? 0 : depth * sin(time * 2 * .pi / period)
        let voice = mood == .listening ? 0.05 * level : 0
        let hop = reduceMotion ? 0 : max(-0.08, min(0.12, lift.velocity * 0.05))
        p.stretchY = 1 + breath + voice + hop
        return p
    }

    /// Nothing is moving: a calm face (the Dock) can stop redrawing.
    public var settled: Bool {
        [gazeX, gazeY, open, blink, smile, tilt, lift, spinSpeed, dim, zz].allSatisfy(\.settled)
            && (mood != .happy) && (spinSpeed.value < 0.01 || calm)
    }
}

/// The character's outline and eyes as points, in unit coordinates (body radius 1, y up). Pure, so it is drawn the
/// same way in the chip, the Dock and the sheets.
public enum FaceShape {
    /// The Twist: five soft lobes leaning a little, as if turning; `spin` turns them.
    public static func body(_ pose: FacePose, points n: Int = 240) -> [(Double, Double)] {
        (0..<n).map { i in
            let a = Double(i) / Double(n) * 2 * .pi
            let rot = 0.3 + pose.spin
            let a2 = a + 0.16 * sin(5 * (a - rot))
            let lobe = pow(max(0, (1 + cos(5 * (a2 - rot))) / 2), 0.55)
            let r = 0.8 + 0.2 * lobe
            return place(r * cos(a), r * sin(a), pose)
        }
    }

    /// Both eyes, each a closed outline (top edge left to right, then bottom edge back).
    public static func eyes(_ pose: FacePose, samples n: Int = 16) -> [[(Double, Double)]] {
        let w = 0.19, h = 0.30, thick = 0.095, arc = 0.12
        let open = min(1, pose.open), wide = max(1, pose.open)
        return [-0.27, 0.27].map { ex in
            let cx = ex + pose.gazeX * 0.13, cy = 0.04 + pose.gazeY * 0.11
            var top: [(Double, Double)] = [], bottom: [(Double, Double)] = []
            for i in 0...n {
                let u = -1 + 2 * Double(i) / Double(n)
                let x = u * w / 2 * wide
                let s = (1 - u * u).squareRoot()
                let taper = pow(max(0, 1 - u * u), 0.25)
                // Open: an upright oval. Shut: a soft "‿" line. Happy: a "^" arc.
                let ovalT = h / 2 * s * wide, ovalB = -h / 2 * s * wide
                let shutC = -arc * 0.6 * (1 - u * u) + arc * 0.3
                let happyC = arc * (1 - u * u) - arc * 0.5
                var t = ovalT * open + (shutC + thick / 2 * taper) * (1 - open)
                var b = ovalB * open + (shutC - thick / 2 * taper) * (1 - open)
                t = t * (1 - pose.smile) + (happyC + thick / 2 * taper) * pose.smile
                b = b * (1 - pose.smile) + (happyC - thick / 2 * taper) * pose.smile
                top.append(place(cx + x, cy + t, pose)); bottom.append(place(cx + x, cy + b, pose))
            }
            return top + bottom.reversed()
        }
    }

    /// The small white glint in each open eye: centre and radius, or nil when the eyes are shut or smiling.
    public static func glints(_ pose: FacePose) -> [(x: Double, y: Double, r: Double)] {
        let a = min(1, pose.open) * (1 - pose.smile)
        guard a > 0.35 else { return [] }
        return [-0.27, 0.27].map { ex in
            let p = place(ex + pose.gazeX * 0.13 + 0.03, 0.04 + pose.gazeY * 0.11 + 0.07 * min(1, pose.open), pose)
            return (p.0, p.1, 0.032 * a)
        }
    }

    /// Squash and stretch about the bottom of the body, then the tilt, then the hop.
    static func place(_ x: Double, _ y: Double, _ pose: FacePose) -> (Double, Double) {
        let sy = pose.stretchY, sx = 1 / sy.squareRoot()
        let x1 = x * sx, y1 = (y + 1) * sy - 1
        let c = cos(pose.tilt), s = sin(pose.tilt)
        return (x1 * c - y1 * s, x1 * s + y1 * c + pose.lift)
    }
}
