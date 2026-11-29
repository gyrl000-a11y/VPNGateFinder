import Foundation
import SwiftData

/// 자위·엣징·관계 이벤트
@Model
final class LibidoLog {
    #Index<LibidoLog>([\.timestamp], [\.type])
    enum Kind: String, CaseIterable { case soloRelease, soloEdgingOnly, partnerIntimacy
        var title: String {
            switch self {
            case .soloRelease: return "솔로"
            case .soloEdgingOnly: return "엣징(비사정)"
            case .partnerIntimacy: return "관계"
            }
        }
    }
    enum TimeOfDay: String, CaseIterable { case morning, afternoon, night
        var title: String { self == .morning ? "오전" : self == .afternoon ? "오후" : "밤" }
    }

    var id: UUID = UUID()
    var timestamp: Date = Date()
    var type: String = Kind.soloRelease.rawValue
    var conditionScore: Int?
    var stimulationLevel: Int?
    /// 그날 횟수 (기본 1)
    var count: Int = 1
    var timeOfDay: String?

    init(kind: Kind, at date: Date = Date(), count: Int = 1) {
        type = kind.rawValue
        timestamp = date
        self.count = count
    }

    var kind: Kind { Kind(rawValue: type) ?? .soloRelease }
}

/// 비축 목표·쿨다운 설정 (한 개만 씀)
@Model
final class EnergySaveConfig {
    var targetSaveHours: Int = 48
    var leadDaysBeforeLowRisk: Int = 2
    var weeklySoloLimit: Int = 5
    var softLockCooldownSec: Int = 15
    var includeWeekends: Bool = false
    var customTargetDates: [Date] = []

    init() {}
}

/// 4단계 상태
enum LibidoState: String {
    case energySave, peakReady, freeWindow, sensitivityReset

    var title: String {
        switch self {
        case .energySave: return "에너지 비축"
        case .peakReady: return "실전 피크"
        case .freeWindow: return "자유 · 유지"
        case .sensitivityReset: return "감도 리셋"
        }
    }

    var detail: String {
        switch self {
        case .energySave: return "저위험 구간이나 목표일이 다가와요. 보관함·브라우저를 열 때 잠깐 쉬어 가고, 엣징은 비사정으로 해요."
        case .peakReady: return "컨디션 100% — 실전 준비 완료. 비축 목표 시간을 채웠고 저위험 구간이에요."
        case .freeWindow: return "특별한 목표가 없는 기간이에요. 자유롭게 하되 기록은 남겨 두세요."
        case .sensitivityReset: return "최근 빈도가 높거나 컨디션이 계속 떨어졌어요. 48~72시간 쉬고 케겔·역케겔 루틴을 먼저 해 보세요."
        }
    }

    var symbol: String {
        switch self {
        case .energySave: return "battery.50percent"
        case .peakReady: return "battery.100percent.bolt"
        case .freeWindow: return "circle.dashed"
        case .sensitivityReset: return "arrow.counterclockwise"
        }
    }

    /// 보관함·브라우저를 열 때 확인창 시간(초). 0이면 없음
    func softLockSeconds(_ cfg: EnergySaveConfig?) -> Int {
        switch self {
        case .energySave, .peakReady: return cfg?.softLockCooldownSec ?? 15
        case .sensitivityReset: return 30
        case .freeWindow: return 0
        }
    }
}

/// 엔진 입력 (SwiftData 없이 테스트할 수 있게 값만)
struct LibidoInput {
    struct Event { var kind: LibidoLog.Kind; var date: Date; var count: Int; var score: Int? }
    var events: [Event]
    var periods: [CycleCalculator.Period]
    var cycleStats: CycleStats?
    var targetSaveHours = 48
    var leadDays = 2
    var weeklySoloLimit = 5
    var includeWeekends = false
    var customTargetDates: [Date] = []
}

enum LibidoStateEngine {
    struct Result: Equatable {
        var state: LibidoState
        /// 마지막 솔로(사정) 후 지난 시간
        var hoursSaved: Double?
        var weeklySolo: Int
        /// 다음 저위험 구간 시작까지 남은 날 (0 = 오늘 시작, nil = 계산 불가)
        var daysToLowRisk: Int?
        var reason: String
    }

    static func evaluate(_ i: LibidoInput, now: Date = Date()) -> Result {
        let cal = CycleCalculator.calendar
        let solos = i.events.filter { $0.kind == .soloRelease && $0.date <= now }
        let lastSolo = solos.map(\.date).max()
        let hours = lastSolo.map { now.timeIntervalSince($0) / 3600 }
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        let weekly = solos.filter { $0.date > weekAgo }.reduce(0) { $0 + max(1, $1.count) }

        // 관계 컨디션 3번 연속 하락
        let scores = i.events.filter { $0.kind == .partnerIntimacy && $0.score != nil && $0.date <= now }
            .sorted { $0.date < $1.date }.suffix(3).compactMap(\.score)
        let declining = scores.count == 3 && scores[0] > scores[1] && scores[1] > scores[2]

        // 주기: 오늘 구간과 다음 저위험 구간까지 남은 날
        var phase: CyclePhase = .unknown
        var pms = false
        var daysToLow: Int?
        if let s = i.cycleStats, !i.periods.isEmpty,
           let info = CycleCalculator.info(for: now, periods: i.periods, stats: s, today: now) {
            phase = info.phase
            pms = info.isPMS
            if !s.withheld {
                let d = info.day
                if d < s.fertileEnd + 1 { daysToLow = s.fertileEnd + 1 - d }
                else if phase == .lutealLow { daysToLow = 0 }
                else { daysToLow = s.avgCycle - d + s.fertileEnd + 1 }
            }
        }

        // 사용자 목표일·주말 D-lead ~ 당일
        let today = cal.startOfDay(for: now)
        var targetSoon = i.customTargetDates.contains { t in
            let dd = CycleCalculator.days(from: today, to: t)
            return dd >= 0 && dd <= i.leadDays
        }
        var targetToday = i.customTargetDates.contains { cal.isDate($0, inSameDayAs: now) }
        if i.includeWeekends {
            for k in 0...i.leadDays {
                let day = CycleCalculator.add(k, to: today)
                if cal.component(.weekday, from: day) == 7 { targetSoon = true; if k == 0 { targetToday = true } }
            }
        }

        let lowNow = phase == .lutealLow
        let lowSoon = daysToLow.map { $0 <= i.leadDays } ?? false
        let saved = hours.map { $0 >= Double(i.targetSaveHours) } ?? true

        if weekly > i.weeklySoloLimit || declining {
            return Result(state: .sensitivityReset, hoursSaved: hours, weeklySolo: weekly, daysToLowRisk: daysToLow,
                          reason: declining ? "관계 컨디션이 3번 연속 떨어짐" : "최근 7일 \(weekly)회 (상한 \(i.weeklySoloLimit)회)")
        }
        if (lowNow || targetToday) && saved {
            return Result(state: .peakReady, hoursSaved: hours, weeklySolo: weekly, daysToLowRisk: daysToLow,
                          reason: "비축 \(Int(hours ?? 0))시간 · " + (lowNow ? "저위험 구간" : "목표일"))
        }
        if lowSoon || lowNow || targetSoon {
            return Result(state: .energySave, hoursSaved: hours, weeklySolo: weekly, daysToLowRisk: daysToLow,
                          reason: lowNow ? "저위험 구간 · 비축 목표까지 \(max(0, i.targetSaveHours - Int(hours ?? 0)))시간"
                              : targetSoon && !lowSoon ? "목표일이 \(i.leadDays)일 안에 있음" : "저위험 구간 D-\(daysToLow ?? 0)")
        }
        let reason: String
        if phase == .period { reason = "생리 기간" }
        else if pms { reason = "PMS 예상 구간" }
        else if let d = daysToLow { reason = "다음 저위험 구간까지 \(d)일" }
        else { reason = "주기 기록이 부족해 목표일·주말만 반영" }
        return Result(state: .freeWindow, hoursSaved: hours, weeklySolo: weekly, daysToLowRisk: daysToLow, reason: reason)
    }

    /// 비축 목표 달성 시각 (지금 이후일 때만)
    static func peakTime(_ i: LibidoInput, now: Date = Date()) -> Date? {
        guard let last = i.events.filter({ $0.kind == .soloRelease }).map(\.date).max() else { return nil }
        let t = last.addingTimeInterval(Double(i.targetSaveHours) * 3600)
        return t > now ? t : nil
    }
}

/// 관계 컨디션과 '직전 비축 시간'·'직전 7일 횟수'를 교차 분석해 개인 최적 구간을 찾는다
enum OptimalSaveAnalyzer {
    enum HoursBucket: Int, CaseIterable { case h0_24, h24_48, h48_72, h72plus
        var title: String { ["0~24시간", "24~48시간", "48~72시간", "72시간+"][rawValue] }
        /// 추천을 적용할 때 쓸 목표 시간
        var target: Int { [24, 36, 48, 72][rawValue] }
        static func of(_ h: Double?) -> HoursBucket {
            guard let h else { return .h72plus }
            return h < 24 ? .h0_24 : h < 48 ? .h24_48 : h < 72 ? .h48_72 : .h72plus
        }
    }
    enum FreqBucket: Int, CaseIterable { case f0_1, f2_3, f4plus
        var title: String { ["주 0~1회", "주 2~3회", "주 4회+"][rawValue] }
        var limit: Int { [1, 3, 5][rawValue] }
        static func of(_ n: Int) -> FreqBucket { n <= 1 ? .f0_1 : n <= 3 ? .f2_3 : .f4plus }
    }

    struct Recommendation: Equatable {
        var hours: HoursBucket
        var freq: FreqBucket
        var averageScore: Double
        var samples: Int
        var text: String {
            String(format: "최적 비축 구간: %@ / %@ (평균 컨디션 %.1f/5)", hours.title, freq.title, averageScore)
        }
    }

    static let minSamples = 5

    struct Sample: Equatable { var hours: HoursBucket; var freq: FreqBucket; var score: Int }

    static func samples(_ events: [LibidoInput.Event], now: Date = Date(), days: Int = 90) -> [Sample] {
        let from = now.addingTimeInterval(-Double(days) * 86_400)
        let solos = events.filter { $0.kind == .soloRelease }
        return events.filter { $0.kind == .partnerIntimacy && $0.date >= from && $0.date <= now }
            .compactMap { e -> Sample? in
                guard let s = e.score else { return nil }
                let last = solos.filter { $0.date < e.date }.map(\.date).max()
                let hours = last.map { e.date.timeIntervalSince($0) / 3600 }
                let weekly = solos.filter { $0.date < e.date && $0.date >= e.date.addingTimeInterval(-7 * 86_400) }
                    .reduce(0) { $0 + max(1, $1.count) }
                return Sample(hours: HoursBucket.of(hours), freq: FreqBucket.of(weekly), score: s)
            }
    }

    static func recommend(_ events: [LibidoInput.Event], now: Date = Date()) -> Recommendation? {
        let s = samples(events, now: now)
        guard s.count >= minSamples else { return nil }
        /// 구간별 평균 점수가 가장 높은 구간 (같으면 표본이 많은 쪽)
        func best<B: Hashable>(_ key: (Sample) -> B) -> (B, Double)? {
            let groups: [B: [Sample]] = Dictionary(grouping: s, by: key)
            var top: (bucket: B, avg: Double, n: Int)?
            for (bucket, list) in groups {
                let total = list.reduce(0) { $0 + $1.score }
                let avg = Double(total) / Double(list.count)
                if let t = top, avg < t.avg || (avg == t.avg && list.count <= t.n) { continue }
                top = (bucket, avg, list.count)
            }
            guard let t = top else { return nil }
            return (t.bucket, t.avg)
        }
        guard let h = best(\.hours), let f = best(\.freq) else { return nil }
        return Recommendation(hours: h.0, freq: f.0, averageScore: h.1, samples: s.count)
    }
}
