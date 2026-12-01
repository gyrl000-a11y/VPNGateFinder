import Foundation

/// 허공 손 제스처 판별 (순수 계산, 테스트 가능)
/// 손이 카메라 위 15~35cm에 있으면 x(사용자 기준 왼쪽 0 → 오른쪽 1)를 넣고, 없으면 nil.
enum HoverGesture: Equatable { case hold, swipeRight, swipeLeft }

struct HoverGestureDetector {
    var holdSeconds = 1.5
    /// 제스처 사이 최소 간격 (오작동 필터)
    var cooldown = 0.35
    var swipeDistance = 0.35
    var swipeWindow = 0.7
    var holdSpread = 0.12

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

        // 손바닥을 1.5초 같은 자리에 멈춤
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

/// 에어 호버 민감도 (설정 슬라이더 값). UserDefaults 키는 APEX 화면의 @AppStorage와 같다
struct HoverTuning: Equatable {
    static let holdKey = "apex.hover.hold"
    static let maxCMKey = "apex.hover.maxCM"
    static let swipeKey = "apex.hover.swipe"
    static let holdRange: ClosedRange<Double> = 1.0...2.5
    static let maxCMRange: ClosedRange<Double> = 25...50
    static let swipeRange: ClosedRange<Double> = 0.2...0.5

    /// 손바닥을 멈춰야 하는 시간(초)
    var holdSeconds = 1.5
    /// 손으로 볼 최대 거리(cm)
    var maxCM = 36.0
    /// 스와이프로 칠 최소 이동 (센서 폭 대비 비율, 작을수록 민감)
    var swipeDistance = 0.35

    init(holdSeconds: Double = 1.5, maxCM: Double = 36, swipeDistance: Double = 0.35) {
        self.holdSeconds = holdSeconds.clamped(to: Self.holdRange)
        self.maxCM = maxCM.clamped(to: Self.maxCMRange)
        self.swipeDistance = swipeDistance.clamped(to: Self.swipeRange)
    }

    static func load(_ d: UserDefaults = .standard) -> HoverTuning {
        HoverTuning(holdSeconds: d.object(forKey: holdKey) as? Double ?? 1.5,
                    maxCM: d.object(forKey: maxCMKey) as? Double ?? 36,
                    swipeDistance: d.object(forKey: swipeKey) as? Double ?? 0.35)
    }

    func apply(to detector: inout HoverGestureDetector, tracker: inout HoverPresenceTracker) {
        detector.holdSeconds = holdSeconds
        detector.swipeDistance = swipeDistance
        tracker.maxDistance = maxCM / 100
    }
}

private extension Double {
    func clamped(to r: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }
}

/// 깊이 점들에서 '손'을 찾기.
/// - TrueDepth는 약 15cm보다 가까우면 깊이를 거의 못 재므로 손은 화면 위 약 15–35cm에 두게 한다.
/// - 화면을 보는 얼굴·벽처럼 오래 그 자리에 있는 것은 '배경'으로 기억하고, 그보다 6cm 이상 가까운 덩어리만 손으로 본다.
/// - 시작 후 처음 2초는 배경만 익힌다 (세션을 열자마자 얼굴을 손으로 착각하지 않게).
struct HoverPresenceTracker {
    struct Result: Equatable { var present: Bool; var x: Double; var nearest: Double? }

    var maxDistance = 0.36
    var band = 0.06
    var minCoverage = 0.012
    var margin = 0.06
    var learnSeconds = 2.0
    var stillSeconds = 8.0

    private var baseline: Double?
    private var startedAt: Double?
    private var stillRef: Double?
    private var stillSince: Double?
    private var farSince: Double?

    init() {}

    /// points: (깊이 m, 화면 가로 위치 0~1), samples: 살펴본 전체 점 수
    mutating func feed(t: Double, points: [(z: Double, x: Double)], samples: Int) -> Result {
        if startedAt == nil { startedAt = t }
        guard samples > 0, !points.isEmpty else { return Result(present: false, x: 0, nearest: nil) }
        let sorted = points.map(\.z).sorted()
        let nearest = sorted[min(sorted.count - 1, sorted.count / 50)]   // 2% 지점: 튀는 점 무시

        // 오래 같은 거리에 있으면 배경(얼굴·벽)으로 기억
        if let ref = stillRef, abs(nearest - ref) < 0.02 {
            if let s = stillSince, t - s >= stillSeconds { baseline = min(baseline ?? .infinity, nearest) }
        } else {
            stillRef = nearest
            stillSince = t
        }
        // 배경보다 멀어진 채로 2초 지나면 배경을 잊음 (얼굴이 비켜남)
        if let b = baseline, nearest > b + 0.05 {
            if let f = farSince, t - f > 2 { baseline = nil; farSince = nil } else if farSince == nil { farSince = t }
        } else {
            farSince = nil
        }

        if let s = startedAt, t - s < learnSeconds {
            baseline = min(baseline ?? .infinity, nearest)
            return Result(present: false, x: 0, nearest: nearest)
        }
        guard nearest <= maxDistance else { return Result(present: false, x: 0, nearest: nearest) }
        if let b = baseline, nearest > b - margin { return Result(present: false, x: 0, nearest: nearest) }

        let cluster = points.filter { $0.z <= nearest + band }
        let coverage = Double(cluster.count) / Double(samples)
        guard coverage >= minCoverage else { return Result(present: false, x: 0, nearest: nearest) }
        let x = cluster.reduce(0) { $0 + $1.x } / Double(cluster.count)
        return Result(present: true, x: x, nearest: nearest)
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
