import CoreGraphics
import Foundation

/// 120fps 도형 궤적·호흡 링 계산 (순수 함수, 테스트 가능)
enum MotionGeometryMath {
    /// BPM이 바뀌어도 도형이 튀지 않게 위상을 이어 붙이는 누적기
    struct PhaseAccumulator: Equatable {
        var anchorSeconds: Double = 0   // 기준 시각 (초)
        var anchorPhase: Double = 0     // 기준 시각의 위상 (회전 수)
        var bpm: Double = 0

        func phase(at t: Double) -> Double { anchorPhase + max(0, t - anchorSeconds) * bpm / 60 }

        /// 지금 위상을 기준으로 다시 잡고 BPM만 바꿈 → 궤적이 끊기지 않음
        mutating func setBPM(_ new: Double, at t: Double) {
            anchorPhase = phase(at: t)
            anchorSeconds = t
            bpm = max(0, new)
        }
    }

    /// 0~1 위상 → 부드러운 왕복 (-1~1)
    static func stroke(_ phase: Double) -> Double { -cos(phase * 2 * .pi) }

    /// 도형 점 위치 (-1~1 정규 좌표, y는 위쪽이 +)
    static func point(_ g: ApexPhase.Geometry, phase p: Double, amplitude a: Double, time t: Double) -> CGPoint {
        let s = stroke(p)
        switch g {
        case .stroke, .burst:
            return CGPoint(x: 0, y: s * a)
        case .rock:
            // 작은 타원을 따라 위아래로 문지르기
            let th = p * 2 * .pi
            return CGPoint(x: sin(th) * 0.28 * a, y: -cos(th) * 0.55 * a)
        case .pair:
            return CGPoint(x: 0, y: s * 0.6 * a)
        case .lock:
            return CGPoint(x: 0, y: s * 0.8 * a)
        case .still, .breath:
            return .zero
        case .grind:
            let th = p * 2 * .pi
            return CGPoint(x: cos(th) * 0.18 * max(a, 0.12), y: sin(th) * 0.18 * max(a, 0.12))
        case .angle:
            // 궤도 자체가 ±30° 천천히 기울어짐
            let tilt = sin(t * 2 * .pi / 12) * .pi / 6
            return CGPoint(x: sin(tilt) * s * a, y: cos(tilt) * s * a)
        case .glide:
            return CGPoint(x: 0, y: sin(p * 2 * .pi) * 0.5 * a)
        }
    }

    /// 생리학적 한숨: 코로 들숨 → 한 번 더 들숨 → 입으로 7초 날숨 (한 주기 10초)
    struct Breath: Equatable {
        var scale: Double    // 0.2~1
        var label: String
    }

    static let sighCycle = 10.0

    static func breath(at t: Double) -> Breath {
        let x = t.truncatingRemainder(dividingBy: sighCycle)
        func ease(_ v: Double) -> Double { v * v * (3 - 2 * v) }
        switch x {
        case ..<1.6: return Breath(scale: 0.2 + 0.55 * ease(x / 1.6), label: "코로 들숨")
        case ..<2.0: return Breath(scale: 0.75, label: "코로 들숨")
        case ..<2.8: return Breath(scale: 0.75 + 0.25 * ease((x - 2.0) / 0.8), label: "한 번 더 들숨")
        case ..<9.8: return Breath(scale: 1.0 - 0.8 * ease((x - 2.8) / 7.0), label: "입으로 길게 내쉬기")
        default: return Breath(scale: 0.2, label: "쉬기")
        }
    }
}
