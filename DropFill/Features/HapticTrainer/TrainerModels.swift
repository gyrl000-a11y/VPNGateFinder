import Foundation
import SwiftData

/// 하루 케겔·역케겔 수행 기록
@Model
final class PFMTSessionLog {
    #Index<PFMTSessionLog>([\.date])
    var id: UUID = UUID()
    var date: Date = Date()
    var programWeek: Int = 1
    var slowReps: Int = 0
    var fastReps: Int = 0
    var reverseReps: Int = 0
    var completed: Bool = false

    init(programWeek: Int) { self.programWeek = programWeek }
}

/// 스톱-스타트(엣징) 세션 기록
@Model
final class EdgingSessionLog {
    #Index<EdgingSessionLog>([\.date])
    var id: UUID = UUID()
    var date: Date = Date()
    var stage: Int = 1
    var totalDurationSec: Double = 0
    var stopCycleCount: Int = 0
    var finishedWithRelease: Bool = false
    /// 1~5 (끝나고 스스로 매김)
    var relaxationScore: Int = 0
    /// 첫 임계점(스톱 1회차)까지 걸린 시간(초)
    var firstThresholdSec: Double? = nil

    init(stage: Int) { self.stage = stage }
}

/// 트레이너 설정 (한 개만 씀)
@Model
final class TrainerSettings {
    /// 0이면 시작일로 자동 계산
    var currentProgramWeek: Int = 0
    var programStartDate: Date = Date()
    var cooldownSec: Int = 25
    var hapticIntensityScale: Double = 1.0
    var dailyReminderHours: [Int] = []
    /// off(햅틱만) / audioOnly / both
    var audioPulseMode: String = "both"
    var audioPulseVolume: Float = 0.6
    var edgingStage: Int = 1
    /// 비사정 엣징 종료 시 2분 역케겔·복식호흡 쿨다운 표시 여부 (켜져 있어도 원탭 스킵 가능)
    var postEdgingCooldownEnabled: Bool = true

    init() {}

    /// 1~12주차
    var week: Int {
        if currentProgramWeek > 0 { return min(12, currentProgramWeek) }
        let d = Calendar.current.dateComponents([.day], from: programStartDate, to: Date()).day ?? 0
        return min(12, max(1, d / 7 + 1))
    }
}

/// 12주 케겔 + 역케겔 루틴 (지근 → 속근 → 역케겔 쿨다운은 항상 마지막, 생략 불가)
enum PFMTProgram {
    enum Kind: String { case contract, rest, flick, inhale, hold, exhale }
    enum Block: String { case slow = "지근 지구력", fast = "속근 순발력", reverse = "역케겔 이완" }

    struct Step: Equatable {
        var kind: Kind
        var seconds: Double
        var block: Block
        var rep: Int
        var reps: Int

        var title: String {
            switch kind {
            case .contract: return "조이기"
            case .rest: return "완전히 풀기"
            case .flick: return "빠르게 조이기"
            case .inhale: return "들숨 · 골반 힘 빼기"
            case .hold: return "그대로 풀어 두기"
            case .exhale: return "날숨"
            }
        }
    }

    struct Level: Equatable {
        var slowContract: Double, slowRest: Double, slowReps: Int
        var fastRest: Double, fastReps: Int
        var inhale: Double, hold: Double, exhale: Double, reverseReps: Int
    }

    static func level(week: Int) -> Level {
        switch week {
        case ...4: return Level(slowContract: 3, slowRest: 6, slowReps: 10, fastRest: 2, fastReps: 10,
                                inhale: 4, hold: 0, exhale: 4, reverseReps: 8)
        case 5...8: return Level(slowContract: 6, slowRest: 6, slowReps: 10, fastRest: 1, fastReps: 15,
                                 inhale: 4, hold: 2, exhale: 4, reverseReps: 10)
        default: return Level(slowContract: 10, slowRest: 10, slowReps: 10, fastRest: 1, fastReps: 20,
                              inhale: 4, hold: 3, exhale: 5, reverseReps: 10)
        }
    }

    static func stageName(week: Int) -> String { week <= 4 ? "입문" : week <= 8 ? "중급" : "고급" }

    static func plan(week: Int) -> [Step] {
        let l = level(week: week)
        var s: [Step] = []
        for r in 1...l.slowReps {
            s.append(Step(kind: .contract, seconds: l.slowContract, block: .slow, rep: r, reps: l.slowReps))
            s.append(Step(kind: .rest, seconds: l.slowRest, block: .slow, rep: r, reps: l.slowReps))
        }
        for r in 1...l.fastReps {
            s.append(Step(kind: .flick, seconds: 1, block: .fast, rep: r, reps: l.fastReps))
            s.append(Step(kind: .rest, seconds: l.fastRest, block: .fast, rep: r, reps: l.fastReps))
        }
        s += reverseBlock(l)
        return s
    }

    static func reverseBlock(_ l: Level) -> [Step] {
        var s: [Step] = []
        for r in 1...l.reverseReps {
            s.append(Step(kind: .inhale, seconds: l.inhale, block: .reverse, rep: r, reps: l.reverseReps))
            if l.hold > 0 { s.append(Step(kind: .hold, seconds: l.hold, block: .reverse, rep: r, reps: l.reverseReps)) }
            s.append(Step(kind: .exhale, seconds: l.exhale, block: .reverse, rep: r, reps: l.reverseReps))
        }
        return s
    }

    static func totalSeconds(_ steps: [Step]) -> Double { steps.reduce(0) { $0 + $1.seconds } }

    /// 엣징 단계 승급: 최근 3번 연속으로 10~15분(600~900초) 버티고 스톱 5회 이상이면 다음 단계
    static func shouldAdvance(stage: Int, recent: [EdgingSessionSummary]) -> Bool {
        guard stage < 3, recent.count >= 3 else { return false }
        return recent.prefix(3).allSatisfy { $0.stage == stage && $0.durationSec >= 600 && $0.stops >= 5 }
    }
}

/// 승급 판정용 요약 (SwiftData 없이 테스트할 수 있게)
struct EdgingSessionSummary: Equatable {
    var stage: Int
    var durationSec: Double
    var stops: Int
}

/// 비사정 엣징 과부하·심야 안내 배너 및 추이 계산 (강제 차단 없음, 순수 함수)
enum EdgingAdvisor {
    struct Advisory: Equatable, Identifiable {
        enum Kind: String { case congestion, lateNight }
        var kind: Kind
        var title: String
        var message: String
        var id: String { kind.rawValue + ":" + title }
    }

    struct TrendPoint: Equatable, Identifiable {
        var id: UUID
        var date: Date
        var durationSec: Double
        var stops: Int
        var firstThresholdSec: Double?
    }

    struct TrendSummary: Equatable {
        var count: Int
        var avgDurationSec: Double
        var avgStops: Double
        var avgFirstThresholdSec: Double?
    }

    /// 같은 날 1회 이상 완료, 15분(900초) 경과, 밤 11시–새벽 3시 시작 시 안내 배너만 반환
    nonisolated static func advisories(todayNonReleaseCount: Int, elapsedSec: Double, startDate: Date,
                                       calendar: Calendar = .current) -> [Advisory] {
        var out: [Advisory] = []
        if todayNonReleaseCount >= 1 {
            out.append(Advisory(
                kind: .congestion,
                title: "오늘 비사정 엣징 \(todayNonReleaseCount)회 완료 · 울혈 주의",
                message: "같은 날 반복하면 골반·전립선 울혈이 올 수 있어요. 원하면 그대로 진행해도 돼요."
            ))
        }
        if elapsedSec >= 900 {
            out.append(Advisory(
                kind: .congestion,
                title: "15분 경과 · 울혈 주의",
                message: "15–20분을 넘기면 울혈과 피로가 쌓이기 쉬워요. 원하면 계속 진행하거나 역케겔로 마무리할 수 있어요."
            ))
        }
        let hour = calendar.component(.hour, from: startDate)
        if hour >= 23 || hour < 3 {
            out.append(Advisory(
                kind: .lateNight,
                title: "심야 시작 · 취침 각성 주의",
                message: "밤 11시–새벽 3시에는 각성으로 잠들기 어려울 수 있어요. 원하면 그대로 진행해도 돼요."
            ))
        }
        return out
    }

    nonisolated static func summarizeTrend(_ points: [TrendPoint]) -> TrendSummary {
        guard !points.isEmpty else {
            return TrendSummary(count: 0, avgDurationSec: 0, avgStops: 0, avgFirstThresholdSec: nil)
        }
        let n = Double(points.count)
        let avgDur = points.reduce(0.0) { $0 + $1.durationSec } / n
        let avgStops = Double(points.reduce(0) { $0 + $1.stops }) / n
        let thresholds = points.compactMap(\.firstThresholdSec)
        let avgFirst = thresholds.isEmpty ? nil : thresholds.reduce(0, +) / Double(thresholds.count)
        return TrendSummary(count: points.count, avgDurationSec: avgDur, avgStops: avgStops, avgFirstThresholdSec: avgFirst)
    }
}
