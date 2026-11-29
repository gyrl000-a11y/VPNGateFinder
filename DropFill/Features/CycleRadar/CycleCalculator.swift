import Foundation

/// 주기 안의 구간
enum CyclePhase: String, CaseIterable {
    case period             // 생리 기간
    case follicularCaution  // 배란 전 주의 (배란이 앞당겨질 수 있음)
    case fertile            // 가임(고위험)
    case lutealLow          // 배란 후 저위험
    case overdue            // 예정일 지남
    case unknown            // 판정 보류

    var title: String {
        switch self {
        case .period: return "생리 기간"
        case .follicularCaution: return "배란 전 주의"
        case .fertile: return "가임기 · 고위험"
        case .lutealLow: return "황체기 · 저위험"
        case .overdue: return "예정일 지남"
        case .unknown: return "판정 보류"
        }
    }
}

/// 최근 주기 기록으로 계산한 통계와 구간 경계 (Day 1 = 생리 시작일)
struct CycleStats: Equatable {
    var cycleLengths: [Int]
    var excludedCount: Int
    var minCycle: Int
    var maxCycle: Int
    var avgCycle: Int
    var stdDev: Double
    var avgPeriodLength: Int
    var buffer: Int
    var confidence: Int
    var withheld: Bool
    var fertileStart: Int
    var fertileEnd: Int
    var pmsStart: Int
    var pmsEnd: Int

    var sampleCount: Int { cycleLengths.count }

    /// d번째 날의 구간. withheld면 생리 기간 외에는 판정하지 않는다
    func phase(day d: Int) -> CyclePhase {
        if d < 1 { return .unknown }
        if d <= avgPeriodLength { return .period }
        if d > avgCycle { return .overdue }
        if withheld { return .unknown }
        if d < fertileStart { return .follicularCaution }
        if d <= fertileEnd { return .fertile }
        return .lutealLow
    }

    func isPMS(day d: Int) -> Bool { d >= pmsStart && d <= pmsEnd }
}

/// 달력 한 칸의 정보
struct CycleDayInfo: Equatable {
    var day: Int
    var phase: CyclePhase
    var isPMS: Bool
    /// 아직 오지 않은 주기를 예상해서 칠한 날
    var isPredicted: Bool
}

/// 생리 시작/종료일만으로 계산하는 보수적인 캘린더 방식 (Ogino-Knaus + 변동폭 보정).
/// 배란일 오차 때문에 피임을 보장하지 않는 참고 지표다.
enum CycleCalculator {
    struct Period: Equatable {
        var start: Date
        var end: Date?
    }

    static let validRange = 21...45
    static let maxCycles = 12

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    static func days(from a: Date, to b: Date) -> Int {
        let c = calendar
        return c.dateComponents([.day], from: c.startOfDay(for: a), to: c.startOfDay(for: b)).day ?? 0
    }

    static func add(_ n: Int, to d: Date) -> Date {
        calendar.date(byAdding: .day, value: n, to: calendar.startOfDay(for: d)) ?? d
    }

    static func stats(periods: [Period], defaultCycle: Int = 28, defaultPeriod: Int = 5,
                      excludeOutliers: Bool = true) -> CycleStats {
        let starts = periods.map { calendar.startOfDay(for: $0.start) }.sorted()
        var gaps: [Int] = []
        if starts.count >= 2 {
            for i in 1..<starts.count { gaps.append(days(from: starts[i - 1], to: starts[i])) }
        }
        let recent = Array(gaps.suffix(maxCycles))
        let lengths = excludeOutliers ? recent.filter { validRange.contains($0) } : recent.filter { $0 > 0 }
        let excluded = recent.count - lengths.count

        let minC = lengths.min() ?? defaultCycle
        let maxC = lengths.max() ?? defaultCycle
        let mean = lengths.isEmpty ? Double(defaultCycle) : Double(lengths.reduce(0, +)) / Double(lengths.count)
        let avg = Int(mean.rounded())
        var sd = 0.0
        if lengths.count >= 2 {
            let ss = lengths.reduce(0.0) { $0 + pow(Double($1) - mean, 2) }
            sd = (ss / Double(lengths.count - 1)).squareRoot()
        }

        let periodLens = periods.compactMap { p -> Int? in
            guard let e = p.end else { return nil }
            let n = days(from: p.start, to: e) + 1
            return (1...15).contains(n) ? n : nil
        }
        let pLen = periodLens.isEmpty ? defaultPeriod
            : Int((Double(periodLens.reduce(0, +)) / Double(periodLens.count)).rounded())

        let buffer = sd >= 3.0 ? 2 : (sd >= 2.0 ? 1 : 0)
        let fStart = max(pLen + 1, minC - 18 - buffer)
        let fEnd = max(fStart, maxC - 11 + buffer)

        let conf = confidence(count: lengths.count, sd: sd)
        let withheld = lengths.count < 3 || sd >= 4.0 || conf < 30

        return CycleStats(cycleLengths: lengths, excludedCount: excluded, minCycle: minC, maxCycle: maxC,
                          avgCycle: avg, stdDev: sd, avgPeriodLength: pLen, buffer: buffer,
                          confidence: conf, withheld: withheld, fertileStart: fStart, fertileEnd: fEnd,
                          pmsStart: max(1, avg - 5), pmsEnd: max(1, avg - 1))
    }

    /// 0~2개: 30% 미만, 3~5개: 60%에서 변동폭만큼 감점, 6개 이상: 85% (변동 적으면 90%, 4일 이상이면 50% 이하)
    static func confidence(count n: Int, sd: Double) -> Int {
        switch n {
        case ..<3:
            return 10 + n * 8
        case 3...5:
            return min(60, max(20, 60 - Int((sd * 6).rounded())))
        default:
            if sd <= 1.5 { return 90 }
            let v = 85 - Int(((sd - 1.5) * 14).rounded())
            return sd >= 4.0 ? min(50, max(20, v)) : min(85, max(30, v))
        }
    }

    /// 날짜 하나의 구간. 기록된 주기는 실제 시작일 기준, 마지막 시작일 이후 미래는 평균 주기로 예상
    static func info(for date: Date, periods: [Period], stats s: CycleStats, today: Date = Date()) -> CycleDayInfo? {
        let day0 = calendar.startOfDay(for: date)
        let sorted = periods.sorted { $0.start < $1.start }
        guard let idx = sorted.lastIndex(where: { calendar.startOfDay(for: $0.start) <= day0 }) else { return nil }
        let p = sorted[idx]
        var d = days(from: p.start, to: day0) + 1
        let isLast = idx == sorted.count - 1
        // 오늘 이후 날짜는 모두 '예상'
        let predicted = isLast && day0 > calendar.startOfDay(for: today)

        let folded = predicted && d > s.avgCycle
        if folded {
            // 아직 안 온 다음 주기: 예정일이 이미 지났으면 내일 시작한다고 보고 평균 주기로 접어서 예상
            let overdue = max(0, days(from: p.start, to: today) + 1 - s.avgCycle)
            d = ((d - 1 - overdue) % s.avgCycle) + 1
        }

        var phase: CyclePhase
        if !folded, let e = p.end, day0 <= calendar.startOfDay(for: e) {
            phase = .period
        } else if !folded, p.end != nil, d <= s.avgPeriodLength {
            // 끝난 날을 기록한 주기는 그 뒤로 생리 기간이 아님
            phase = s.withheld ? .unknown : .follicularCaution
        } else if !isLast && d > s.avgCycle {
            // 지난 주기인데 평균보다 길었던 날: 다음 시작 전까지 저위험으로 표시하지 않음
            phase = .unknown
        } else {
            phase = s.phase(day: d)
        }
        if predicted && phase == .overdue { phase = .unknown }
        return CycleDayInfo(day: d, phase: phase, isPMS: s.isPMS(day: d) && phase != .period, isPredicted: predicted)
    }

    /// 마지막 시작일 기준 다음 예정일 (오늘이 이미 지났으면 그대로 돌려줌 → 화면에서 '지남' 표시)
    static func nextPeriodStart(periods: [Period], stats s: CycleStats) -> Date? {
        guard let last = periods.map(\.start).max() else { return nil }
        return add(s.avgCycle, to: last)
    }
}
