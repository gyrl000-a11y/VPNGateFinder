import XCTest
@testable import DropFill

final class TrainerLibidoTests: XCTestCase {
    // MARK: 12주 루틴

    func testWeekLevelsMatchProgramTable() {
        let w1 = PFMTProgram.level(week: 1)
        XCTAssertEqual([w1.slowContract, w1.slowRest, w1.fastRest, w1.inhale, w1.hold, w1.exhale], [3, 6, 2, 4, 0, 4])
        XCTAssertEqual([w1.slowReps, w1.fastReps, w1.reverseReps], [10, 10, 8])
        let w6 = PFMTProgram.level(week: 6)
        XCTAssertEqual([w6.slowContract, w6.slowRest, w6.fastRest, w6.hold], [6, 6, 1, 2])
        XCTAssertEqual(w6.fastReps, 15)
        let w12 = PFMTProgram.level(week: 12)
        XCTAssertEqual([w12.slowContract, w12.slowRest, w12.hold, w12.exhale], [10, 10, 3, 5])
        XCTAssertEqual(w12.fastReps, 20)
    }

    func testPlanEndsWithMandatoryReverseCooldown() {
        let p = PFMTProgram.plan(week: 1)
        XCTAssertEqual(p.first?.kind, .contract)
        XCTAssertEqual(p.last?.block, .reverse, "역케겔 쿨다운이 항상 마지막")
        XCTAssertEqual(p.filter { $0.kind == .contract }.count, 10)
        XCTAssertEqual(p.filter { $0.kind == .flick }.count, 10)
        XCTAssertEqual(p.filter { $0.kind == .inhale }.count, 8)
        // 1주차: 10×(3+6) + 10×(1+2) + 8×(4+4) = 90 + 30 + 64
        XCTAssertEqual(PFMTProgram.totalSeconds(p), 184)
        let p9 = PFMTProgram.plan(week: 9)
        XCTAssertEqual(p9.filter { $0.kind == .hold }.count, 10)
    }

    func testEdgingStageAdvance() {
        let good = EdgingSessionSummary(stage: 1, durationSec: 700, stops: 5)
        let short = EdgingSessionSummary(stage: 1, durationSec: 500, stops: 5)
        XCTAssertTrue(PFMTProgram.shouldAdvance(stage: 1, recent: [good, good, good]))
        XCTAssertFalse(PFMTProgram.shouldAdvance(stage: 1, recent: [good, short, good]))
        XCTAssertFalse(PFMTProgram.shouldAdvance(stage: 1, recent: [good, good]))
        XCTAssertFalse(PFMTProgram.shouldAdvance(stage: 3, recent: [good, good, good]), "3단계가 마지막")
    }

    // MARK: 리비도 상태 머신

    private let cal = CycleCalculator.calendar
    private func day(_ base: Date, _ n: Int, hour: Int = 12) -> Date {
        cal.date(bySettingHour: hour, minute: 0, second: 0, of: CycleCalculator.add(n, to: base))!
    }

    /// 28일 주기 6번 → 가임 10~17일째, 저위험 18~28일째
    private func cycleInput(lastStart: Date, events: [LibidoInput.Event] = []) -> LibidoInput {
        var starts = [CycleCalculator.add(-28 * 6, to: lastStart)]
        for _ in 0..<6 { starts.append(CycleCalculator.add(28, to: starts.last!)) }
        let periods = starts.map { CycleCalculator.Period(start: $0, end: CycleCalculator.add(4, to: $0)) }
        return LibidoInput(events: events, periods: periods, cycleStats: CycleCalculator.stats(periods: periods))
    }

    func testEnergySaveBeforeLowRiskThenPeak() {
        let base = cal.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        // 16일째(저위험 18일째 시작 D-2), 마지막 솔로 20시간 전 → 비축
        let now16 = day(base, 15)
        var i = cycleInput(lastStart: base, events: [.init(kind: .soloRelease, date: now16.addingTimeInterval(-20 * 3600), count: 1, score: nil)])
        let r16 = LibidoStateEngine.evaluate(i, now: now16)
        XCTAssertEqual(r16.state, .energySave)
        XCTAssertEqual(r16.daysToLowRisk, 2)
        XCTAssertEqual(r16.hoursSaved ?? 0, 20, accuracy: 0.01)

        // 19일째(저위험), 마지막 솔로 3일 전 → 피크
        let now19 = day(base, 18)
        i.events = [.init(kind: .soloRelease, date: now19.addingTimeInterval(-72 * 3600), count: 1, score: nil)]
        XCTAssertEqual(LibidoStateEngine.evaluate(i, now: now19).state, .peakReady)

        // 19일째인데 비축 10시간 → 아직 비축
        i.events = [.init(kind: .soloRelease, date: now19.addingTimeInterval(-10 * 3600), count: 1, score: nil)]
        XCTAssertEqual(LibidoStateEngine.evaluate(i, now: now19).state, .energySave)
    }

    func testFreeWindowDuringPeriodAndFarFromLowRisk() {
        let base = cal.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let i = cycleInput(lastStart: base)
        let r = LibidoStateEngine.evaluate(i, now: day(base, 2))     // 3일째 생리 기간
        XCTAssertEqual(r.state, .freeWindow)
        XCTAssertEqual(r.reason, "생리 기간")
        XCTAssertEqual(LibidoStateEngine.evaluate(i, now: day(base, 8)).state, .freeWindow)  // 9일째, 저위험까지 9일
    }

    func testSensitivityResetOnHighFrequencyOrDecliningScores() {
        let base = cal.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let now = day(base, 8)
        var i = cycleInput(lastStart: base, events: (1...3).map {
            .init(kind: .soloRelease, date: now.addingTimeInterval(-Double($0) * 86_400), count: 2, score: nil)
        })
        let r = LibidoStateEngine.evaluate(i, now: now)
        XCTAssertEqual(r.weeklySolo, 6)
        XCTAssertEqual(r.state, .sensitivityReset, "주 6회 > 상한 5회")

        i.events = [5, 4, 3].enumerated().map { k, s in
            .init(kind: .partnerIntimacy, date: now.addingTimeInterval(-Double(10 - k) * 86_400), count: 1, score: s)
        }
        XCTAssertEqual(LibidoStateEngine.evaluate(i, now: now).state, .sensitivityReset, "컨디션 5→4→3 연속 하락")
    }

    func testPartnerReleaseResetsSaveAndStartsRecovery() {
        let now = cal.date(from: DateComponents(year: 2026, month: 5, day: 10, hour: 22))!
        var i = LibidoInput(events: [
            .init(kind: .soloRelease, date: now.addingTimeInterval(-80 * 3600), count: 1, score: nil),
            .init(kind: .partnerIntimacy, date: now.addingTimeInterval(-5 * 3600), count: 1, score: 4),
        ], periods: [], cycleStats: nil)
        var r = LibidoStateEngine.evaluate(i, now: now)
        XCTAssertEqual(r.state, .recovery, "관계에서 사정하면 24시간 회복기")
        XCTAssertEqual(r.hoursSaved ?? 0, 5, accuracy: 0.01, "비축은 관계 시점부터 다시")
        XCTAssertEqual(r.weeklyTotal, 2)
        XCTAssertEqual(r.weeklySolo, 1)
        XCTAssertEqual(LibidoStateEngine.peakTime(i, now: now), now.addingTimeInterval(-5 * 3600 + 48 * 3600))
        XCTAssertEqual(r.recoveryEnds, now.addingTimeInterval(19 * 3600), "회복기는 관계 후 24시간에 끝남")

        // 비사정 관계는 비축을 깎지 않음
        i.events[1].count = 0
        r = LibidoStateEngine.evaluate(i, now: now)
        XCTAssertEqual(r.hoursSaved ?? 0, 80, accuracy: 0.01)
        XCTAssertNotEqual(r.state, .recovery)
        XCTAssertEqual(r.weeklyTotal, 1)
        XCTAssertNil(r.recoveryEnds)
        // 미래 시각으로 잘못 넣은 기록은 비축 계산에 안 씀
        var future = i
        future.events.append(.init(kind: .soloRelease, date: now.addingTimeInterval(10 * 3600), count: 1, score: nil))
        XCTAssertEqual(LibidoStateEngine.peakTime(future, now: now), LibidoStateEngine.peakTime(i, now: now))

        // 30시간 지나면 회복기 끝
        i.events[1].count = 1
        XCTAssertNotEqual(LibidoStateEngine.evaluate(i, now: now.addingTimeInterval(25 * 3600)).state, .recovery)

        // 솔로 상한 안이어도 관계 포함 사정이 너무 많으면 감도 리셋(피로)
        i.events = (0..<9).map { .init(kind: .partnerIntimacy, date: now.addingTimeInterval(-Double($0) * 17 * 3600 - 30 * 3600),
                                       count: 1, score: nil) }
        let f = LibidoStateEngine.evaluate(i, now: now)
        XCTAssertEqual(f.state, .sensitivityReset, "주 9회 > 상한 5 + 3")
    }

    func testCustomTargetDateWithoutCycleData() {
        let now = cal.date(from: DateComponents(year: 2026, month: 5, day: 10, hour: 12))!
        var i = LibidoInput(events: [], periods: [], cycleStats: nil)
        i.customTargetDates = [CycleCalculator.add(1, to: now)]
        XCTAssertEqual(LibidoStateEngine.evaluate(i, now: now).state, .energySave)
        i.customTargetDates = [cal.startOfDay(for: now)]
        XCTAssertEqual(LibidoStateEngine.evaluate(i, now: now).state, .peakReady, "기록이 없으면 비축 충분으로 봄")
        i.customTargetDates = []
        XCTAssertEqual(LibidoStateEngine.evaluate(i, now: now).state, .freeWindow)
    }

    // MARK: 최적 비축 구간

    func testOptimalSaveNeedsFiveSamplesAndPicksBestBuckets() {
        let t0 = cal.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 22))!
        var ev: [LibidoInput.Event] = []
        // 관계 6번: 비축 60시간이면 5점, 20시간이면 2점
        for k in 0..<6 {
            let p = t0.addingTimeInterval(Double(k) * 10 * 86_400)
            let gap = k % 2 == 0 ? 60.0 : 20.0
            ev.append(.init(kind: .soloRelease, date: p.addingTimeInterval(-gap * 3600), count: 1, score: nil))
            ev.append(.init(kind: .partnerIntimacy, date: p, count: 1, score: k % 2 == 0 ? 5 : 2))
        }
        let now = t0.addingTimeInterval(60 * 86_400)
        XCTAssertNil(OptimalSaveAnalyzer.recommend(Array(ev.prefix(8)), now: now), "샘플 4개는 부족")
        let r = OptimalSaveAnalyzer.recommend(ev, now: now)
        XCTAssertEqual(r?.hours, .h48_72)
        XCTAssertEqual(r?.freq, .f0_1)
        XCTAssertEqual(r?.averageScore ?? 0, 5, accuracy: 0.01)
        XCTAssertEqual(r?.hours.target, 48)
        XCTAssertTrue(r?.text.contains("48~72시간") ?? false)
    }
}
