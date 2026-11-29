import XCTest
@testable import DropFill

/// 주기 레이더 계산 (보수적 캘린더 방식) 검증
final class CycleCalculatorTests: XCTestCase {
    private let cal = CycleCalculator.calendar
    private var base: Date { cal.date(from: DateComponents(year: 2026, month: 1, day: 5))! }

    /// 시작 간격 목록으로 기록 만들기 (각 생리 기간 5일)
    private func periods(gaps: [Int], periodDays: Int? = 5) -> [CycleCalculator.Period] {
        var starts = [base]
        for g in gaps { starts.append(CycleCalculator.add(g, to: starts.last!)) }
        return starts.map { s in
            .init(start: s, end: periodDays.map { CycleCalculator.add($0 - 1, to: s) })
        }
    }

    func testRegularCycles() {
        let s = CycleCalculator.stats(periods: periods(gaps: [28, 28, 28, 28, 28, 28]))
        XCTAssertEqual(s.sampleCount, 6)
        XCTAssertEqual(s.avgCycle, 28)
        XCTAssertEqual(s.minCycle, 28)
        XCTAssertEqual(s.maxCycle, 28)
        XCTAssertEqual(s.stdDev, 0, accuracy: 0.001)
        XCTAssertEqual(s.avgPeriodLength, 5)
        XCTAssertEqual(s.buffer, 0)
        XCTAssertEqual(s.fertileStart, 10)   // max(6, 28 - 18)
        XCTAssertEqual(s.fertileEnd, 17)     // 28 - 11
        XCTAssertEqual(s.confidence, 90)
        XCTAssertFalse(s.withheld)

        XCTAssertEqual(s.phase(day: 3), .period)
        XCTAssertEqual(s.phase(day: 8), .follicularCaution)
        XCTAssertEqual(s.phase(day: 12), .fertile)
        XCTAssertEqual(s.phase(day: 20), .lutealLow)
        XCTAssertEqual(s.phase(day: 30), .overdue)
        XCTAssertTrue(s.isPMS(day: 23))
        XCTAssertTrue(s.isPMS(day: 27))
        XCTAssertFalse(s.isPMS(day: 28))
    }

    func testTooFewCyclesWithholdsSafeDays() {
        let s = CycleCalculator.stats(periods: periods(gaps: [28]))
        XCTAssertEqual(s.sampleCount, 1)
        XCTAssertLessThan(s.confidence, 30)
        XCTAssertTrue(s.withheld)
        XCTAssertEqual(s.phase(day: 2), .period, "생리 기간은 판정 보류여도 표시")
        XCTAssertEqual(s.phase(day: 20), .unknown, "데이터 부족이면 저위험이라고 하지 않음")

        let none = CycleCalculator.stats(periods: [], defaultCycle: 30, defaultPeriod: 6)
        XCTAssertEqual(none.avgCycle, 30)
        XCTAssertEqual(none.avgPeriodLength, 6)
        XCTAssertTrue(none.withheld)
    }

    func testIrregularCyclesWidenFertileWindow() {
        // 평균 29.5, 표준편차 약 3.94 → 버퍼 2
        let s = CycleCalculator.stats(periods: periods(gaps: [26, 30, 33, 25, 35, 28]))
        XCTAssertEqual(s.stdDev, 3.94, accuracy: 0.01)
        XCTAssertEqual(s.buffer, 2)
        XCTAssertEqual(s.minCycle, 25)
        XCTAssertEqual(s.maxCycle, 35)
        XCTAssertEqual(s.fertileStart, 6)    // max(6, 25 - 18 - 2 = 5)
        XCTAssertEqual(s.fertileEnd, 26)     // 35 - 11 + 2
        XCTAssertFalse(s.withheld)
        XCTAssertTrue((45...60).contains(s.confidence), "\(s.confidence)")
    }

    func testVeryIrregularIsWithheld() {
        let s = CycleCalculator.stats(periods: periods(gaps: [22, 36, 24, 40, 23, 38]))
        XCTAssertGreaterThanOrEqual(s.stdDev, 4)
        XCTAssertTrue(s.withheld)
        XCTAssertLessThanOrEqual(s.confidence, 50)
    }

    func testOutlierExcluded() {
        // 60일: 기록을 한 번 빠뜨린 것으로 보고 제외
        let s = CycleCalculator.stats(periods: periods(gaps: [28, 29, 60, 28, 27]))
        XCTAssertEqual(s.excludedCount, 1)
        XCTAssertEqual(s.sampleCount, 4)
        XCTAssertEqual(s.maxCycle, 29)
        let all = CycleCalculator.stats(periods: periods(gaps: [28, 29, 60, 28, 27]), excludeOutliers: false)
        XCTAssertEqual(all.excludedCount, 0)
        XCTAssertEqual(all.maxCycle, 60)
    }

    func testMidRangeConfidence() {
        XCTAssertEqual(CycleCalculator.confidence(count: 3, sd: 0), 60)
        XCTAssertEqual(CycleCalculator.confidence(count: 4, sd: 2), 48)
        XCTAssertLessThan(CycleCalculator.confidence(count: 2, sd: 0), 30)
    }

    func testDayInfoUsesRecordedEndAndPredictsNextCycle() {
        let ps = periods(gaps: [28, 28, 28, 28, 28, 28])
        let s = CycleCalculator.stats(periods: ps)
        let last = ps.last!.start
        let today = CycleCalculator.add(9, to: last)                 // 10일째

        let d10 = CycleCalculator.info(for: today, periods: ps, stats: s, today: today)!
        XCTAssertEqual(d10.day, 10)
        XCTAssertEqual(d10.phase, .fertile)
        XCTAssertFalse(d10.isPredicted)

        // 다음 주기 첫날 (29일째) → 예상 생리 기간
        let next = CycleCalculator.info(for: CycleCalculator.add(28, to: last), periods: ps, stats: s, today: today)!
        XCTAssertEqual(next.day, 1)
        XCTAssertEqual(next.phase, .period)
        XCTAssertTrue(next.isPredicted)

        // 지난 주기: 기록한 끝난 날(5일째)까지 생리, 그 다음 날은 생리 아님
        let prevStart = ps[ps.count - 2].start
        XCTAssertEqual(CycleCalculator.info(for: CycleCalculator.add(4, to: prevStart), periods: ps, stats: s, today: today)?.phase, .period)
        XCTAssertEqual(CycleCalculator.info(for: CycleCalculator.add(5, to: prevStart), periods: ps, stats: s, today: today)?.phase, .follicularCaution)

        // 첫 기록 이전은 정보 없음
        XCTAssertNil(CycleCalculator.info(for: CycleCalculator.add(-1, to: base), periods: ps, stats: s, today: today))

        XCTAssertEqual(CycleCalculator.nextPeriodStart(periods: ps, stats: s), CycleCalculator.add(28, to: last))
    }

    func testOverdueToday() {
        let ps = periods(gaps: [28, 28, 28, 28, 28, 28])
        let s = CycleCalculator.stats(periods: ps)
        let today = CycleCalculator.add(30, to: ps.last!.start)       // 31일째
        XCTAssertEqual(CycleCalculator.info(for: today, periods: ps, stats: s, today: today)?.phase, .overdue)
        // 내일부터는 새 주기가 시작된다고 예상
        let tomorrow = CycleCalculator.info(for: CycleCalculator.add(1, to: today), periods: ps, stats: s, today: today)!
        XCTAssertEqual(tomorrow.day, 1)
        XCTAssertTrue(tomorrow.isPredicted)
    }

    func testNotificationsArePlainAndRespectWithheld() {
        let ps = periods(gaps: [28, 28, 28, 28, 28, 28])
        let s = CycleCalculator.stats(periods: ps)
        let last = ps.last!.start
        let now = CycleCalculator.add(1, to: last)
        let ev = CycleNotificationScheduler.events(periods: ps, stats: s, pmsAlertDaysBefore: 2, now: now)
        let first = ev.filter { $0.id.hasPrefix("cycle.0.") }
        XCTAssertEqual(first.map(\.title), ["가임기 고위험 구간 시작", "황체기 저위험 구간 진입 — 컨디션 관리 시작", "PMS D-2 주의", "예상 생리 시작일 D-1"])

        func dayOf(_ id: String) -> Int? {
            ev.first { $0.id == id }.map { CycleCalculator.days(from: last, to: $0.date) + 1 }
        }
        XCTAssertEqual(dayOf("cycle.0.fertile"), 10)
        XCTAssertEqual(dayOf("cycle.0.low"), 18)
        XCTAssertEqual(dayOf("cycle.0.pms"), 21)      // PMS 23일째의 2일 전
        XCTAssertEqual(dayOf("cycle.0.period"), 28)   // 다음 시작(29일째) 하루 전
        XCTAssertEqual(ev.first.map { cal.component(.hour, from: $0.date) }, CycleNotificationScheduler.hour)
        XCTAssertTrue(ev.allSatisfy { $0.date > now })

        // 판정 보류면 가임·저위험 알림은 없음
        let few = periods(gaps: [28])
        let ws = CycleCalculator.stats(periods: few)
        let wev = CycleNotificationScheduler.events(periods: few, stats: ws, pmsAlertDaysBefore: 2,
                                                    now: CycleCalculator.add(1, to: few.last!.start))
        XCTAssertFalse(wev.contains { $0.id.hasSuffix(".fertile") || $0.id.hasSuffix(".low") })
        XCTAssertTrue(wev.contains { $0.id.hasSuffix(".period") })
    }
}
