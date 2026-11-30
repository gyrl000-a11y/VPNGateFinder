import Foundation

/// 허공 손 제스처 판별 (순수 계산, 테스트 가능)
/// 손이 카메라 위 8~25cm에 있으면 x(사용자 기준 왼쪽 0 → 오른쪽 1)를 넣고, 없으면 nil.
enum HoverGesture: Equatable { case hold, swipeRight, swipeLeft }

struct HoverGestureDetector {
    var holdSeconds = 0.8
    /// 제스처 사이 최소 간격 (오작동 필터)
    var cooldown = 0.35
    var swipeDistance = 0.35
    var swipeWindow = 0.7
    var holdSpread = 0.08

    private var presentSince: Double?
    private var track: [(t: Double, x: Double)] = []
    private var lastFire = -10.0
    private var holdFired = false

    init() {}

    mutating func feed(t: Double, x: Double?) -> HoverGesture? {
        guard let x else {
            let g = presentSince != nil ? swipe(now: t, final: true) : nil
            presentSince = nil
            track = []
            holdFired = false
            return g
        }
        if presentSince == nil { presentSince = t }
        track.append((t, x))
        track.removeAll { t - $0.t > 1.2 }

        if let g = swipe(now: t, final: false) { return g }

        // 손바닥을 0.8초 같은 자리에 멈춤
        if !holdFired, let since = presentSince, t - since >= holdSeconds, t - lastFire >= cooldown {
            let recent = track.filter { t - $0.t <= holdSeconds }.map(\.x)
            if let lo = recent.min(), let hi = recent.max(), hi - lo < holdSpread, recent.count >= 4 {
                holdFired = true
                lastFire = t
                return .hold
            }
        }
        return nil
    }

    private mutating func swipe(now t: Double, final: Bool) -> HoverGesture? {
        guard t - lastFire >= cooldown, !holdFired else { return nil }
        let recent = track.filter { t - $0.t <= swipeWindow }
        guard recent.count >= 3, let first = recent.first, let last = recent.last else { return nil }
        let dx = last.x - first.x
        guard abs(dx) >= swipeDistance else { return nil }
        lastFire = t
        track = []
        holdFired = true      // 같은 손이 머무는 동안 정지로 잘못 잡히지 않게
        return dx > 0 ? .swipeRight : .swipeLeft
    }
}

/// 매트리스 흔들림 → 분당 움직임 수 (BPM)
enum CadenceMath {
    /// samples: 100Hz 가속도 크기. 0.5~4Hz(30~240 BPM)에서 가장 센 주파수를 0.02Hz 간격으로 찾음
    static func dominantBPM(_ samples: [Double], rate: Double = 100) -> (bpm: Double, confidence: Double)? {
        let n = samples.count
        guard n >= 128 else { return nil }
        let mean = samples.reduce(0, +) / Double(n)
        // 한 창(Hann)으로 가장자리 튐 줄이기
        let x = samples.enumerated().map { i, v in (v - mean) * (0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(n - 1))) }
        var best = (f: 0.0, p: 0.0)
        var total = 0.0, count = 0.0
        var f = 0.5
        while f <= 4.0 {
            var re = 0.0, im = 0.0
            let w = 2 * Double.pi * f / rate
            for (i, v) in x.enumerated() {
                re += v * cos(w * Double(i))
                im -= v * sin(w * Double(i))
            }
            let p = re * re + im * im
            total += p
            count += 1
            if p > best.p { best = (f, p) }
            f += 0.02
        }
        guard best.p > 0, count > 0 else { return nil }
        let confidence = best.p / (total / count)
        // 너무 약하거나 고르게 퍼진 흔들림은 무시 (가만히 있을 때)
        let energy = x.reduce(0) { $0 + $1 * $1 } / Double(n)
        guard confidence > 3, energy > 1e-5 else { return nil }
        return (best.f * 60, confidence)
    }
}

/// 시선 1.5초 머무름
struct GazeDwellDetector {
    enum Zone: Equatable { case none, topLeft, topRight }
    var dwell = 1.5
    private var zone: Zone = .none
    private var since = 0.0
    private var fired = false

    init() {}

    mutating func feed(t: Double, zone z: Zone) -> Zone? {
        if z != zone { zone = z; since = t; fired = false; return nil }
        guard z != .none, !fired, t - since >= dwell else { return nil }
        fired = true
        return z
    }
}
