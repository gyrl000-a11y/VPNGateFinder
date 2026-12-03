import Foundation
import SwiftData
import UIKit
import XCTest
@testable import DropFill

/// v3.3 업데이트 기능 단위 테스트 (통합 달력 · 챌린지 · 쿨다운 · 엣징 · 햅틱 복구 · 통합 피드 · 회전)
final class V33UpdateTests: XCTestCase {

    // MARK: 1. 통합 활동 달력

    func testDayActivitySummaryAndLibidoEngineIntegration() {
        let cal = CycleCalculator.calendar
        let day1 = cal.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 21))!
        let day2 = cal.date(from: DateComponents(year: 2026, month: 10, day: 11, hour: 22))!

        var events: [LibidoInput.Event] = [
            .init(kind: .soloRelease, date: day1, count: 2, score: nil),
            .init(kind: .soloEdgingOnly, date: day1, count: 1, score: nil),
            .init(kind: .partnerIntimacy, date: day1, count: 0, score: 5),
            .init(kind: .partnerIntimacy, date: day2, count: 1, score: 4),
        ]

        let s1 = DayActivitySummary.summarize(events, on: day1, calendar: cal)
        XCTAssertEqual(s1.soloCount, 2)
        XCTAssertEqual(s1.edgingCount, 1)
        XCTAssertEqual(s1.partnerCount, 1)
        XCTAssertTrue(s1.hasAny)

        // 비사정 관계(count = 0)와 비사정 엣징은 사정 횟수에 합산되지 않음
        let res = LibidoStateEngine.evaluate(LibidoInput(events: events, periods: [], cycleStats: nil), now: day2.addingTimeInterval(3600))
        XCTAssertEqual(res.weeklySolo, 2)
        XCTAssertEqual(res.weeklyTotal, 3)
        XCTAssertEqual(res.state, .recovery)

        // 삭제 후 즉시 반영
        events.removeAll { cal.isDate($0.date, inSameDayAs: day2) }
        let resAfterDelete = LibidoStateEngine.evaluate(LibidoInput(events: events, periods: [], cycleStats: nil), now: day2.addingTimeInterval(3600))
        XCTAssertEqual(resAfterDelete.weeklyTotal, 2)
        XCTAssertNotEqual(resAfterDelete.state, .recovery)
    }

    // MARK: 2. 오늘의 챌린지 필터 · 랜덤 요소 · 항목별 잠금 리롤

    func testChallengeGoalFilterAndLockedReroll() {
        let now = Date()
        let ctx = SoloChallengeDirector.Context(
            tagLastWatched: ["A": now.addingTimeInterval(-10 * 86_400), "B": now],
            clipCount: 4,
            state: .freeWindow,
            goalFilter: .nonReleaseOnly,
            hasHeatmapPeaks: true
        )
        let first = SoloChallengeDirector.make(ctx, now: now, random: { 0.1 })
        XCTAssertEqual(first.finishGoal, .nonRelease)
        XCTAssertTrue((3...6).contains(first.stops))
        XCTAssertTrue([0.75, 1.0, 1.25].contains(first.playbackRate))

        // 마무리 포함 필터는 sensoryReset 제외
        let releaseCtx = SoloChallengeDirector.Context(
            tagLastWatched: ["A": now],
            clipCount: 3,
            state: .energySave,
            goalFilter: .withRelease,
            hasHeatmapPeaks: true
        )
        let rel = SoloChallengeDirector.make(releaseCtx, now: now, random: { 0.0 })
        XCTAssertNotEqual(rel.category, .sensoryReset)
        XCTAssertEqual(rel.finishGoal, .releaseAllowed)

        // 잠긴 항목(stops, playbackRate, twistRule, minutes)은 리롤 시 유지
        var locks = ChallengeLocks()
        locks.toggle(.stops)
        locks.toggle(.playbackRate)
        locks.toggle(.twistRule)
        locks.toggle(.minutes)
        let rerolled = SoloChallengeDirector.make(ctx, now: now, previous: first, locks: locks, random: { 0.9 })
        XCTAssertEqual(rerolled.stops, first.stops)
        XCTAssertEqual(rerolled.playbackRate, first.playbackRate)
        XCTAssertEqual(rerolled.twistRule, first.twistRule)
        XCTAssertEqual(rerolled.minutes, first.minutes)

        // 상단 필터(비사정 전용)는 잠긴 goal(마무리 허용)보다 우선
        var goalLocks = ChallengeLocks()
        goalLocks.toggle(.goal)
        let forcedNonRelease = SoloChallengeDirector.make(ctx, now: now, previous: rel, locks: goalLocks, random: { 0.5 })
        XCTAssertEqual(forcedNonRelease.finishGoal, .nonRelease)
    }

    // MARK: 3. 쿨다운 행동 지시

    func testCooldownGuidePhasesAndInstructions() {
        XCTAssertEqual(CooldownGuide.phase(remainingSeconds: 20, totalSeconds: 25, breathIn: true), .inhale)
        XCTAssertTrue(CooldownGuide.instruction(remainingSeconds: 20, totalSeconds: 25, breathIn: true).contains("들숨"))
        XCTAssertEqual(CooldownGuide.phase(remainingSeconds: 12, totalSeconds: 25, breathIn: false), .exhale)
        XCTAssertTrue(CooldownGuide.instruction(remainingSeconds: 12, totalSeconds: 25, breathIn: false).contains("역케겔 유지"))
        XCTAssertEqual(CooldownGuide.phase(remainingSeconds: 2, totalSeconds: 25, breathIn: false), .preparingResume)
        XCTAssertTrue(CooldownGuide.instruction(remainingSeconds: 2, totalSeconds: 25, breathIn: false).contains("잠시 뒤 다시 시작"))
    }

    // MARK: 4. 비사정 엣징 배너 · 추이 · 백업 호환

    func testEdgingAdvisoriesTrendAndBackupCompatibility() throws {
        let cal = CycleCalculator.calendar
        let lateNight = cal.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 23, minute: 30))!
        let adv = EdgingAdvisor.advisories(todayNonReleaseCount: 1, elapsedSec: 960, startDate: lateNight, calendar: cal)
        XCTAssertEqual(adv.count, 3)
        XCTAssertEqual(adv.filter { $0.kind == .congestion }.count, 2)
        XCTAssertEqual(adv.filter { $0.kind == .lateNight }.count, 1)

        let points = [
            EdgingAdvisor.TrendPoint(id: UUID(), date: lateNight, durationSec: 600, stops: 4, firstThresholdSec: 180),
            EdgingAdvisor.TrendPoint(id: UUID(), date: lateNight, durationSec: 900, stops: 6, firstThresholdSec: 240),
        ]
        let summary = EdgingAdvisor.summarizeTrend(points)
        XCTAssertEqual(summary.count, 2)
        XCTAssertEqual(summary.avgDurationSec, 750, accuracy: 0.01)
        XCTAssertEqual(summary.avgStops, 5, accuracy: 0.01)
        XCTAssertEqual(summary.avgFirstThresholdSec ?? 0, 210, accuracy: 0.01)

        // 구버전 JSON 백업(신규 필드 없음)도 정상 디코딩
        let oldJSON = """
        {"createdAt":"2026-10-01T00:00:00Z","app":"DropFill","edging":[{"id":"\(UUID().uuidString)","date":"2026-10-01T00:00:00Z","stage":1,"sec":600,"stops":5,"release":false,"relax":4}],"trainerSettings":{"week":1,"start":"2026-10-01T00:00:00Z","cooldown":25,"scale":1,"hours":[],"audio":"both","volume":0.6,"stage":1}}
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let payload = try dec.decode(BackupPayload.self, from: Data(oldJSON.utf8))
        XCTAssertNil(payload.edging.first?.firstThreshold)
        XCTAssertNil(payload.trainerSettings?.postCooldown)
    }

    // MARK: 5. CoreHaptics 복구 정책

    func testHapticRecoveryPolicy() {
        var state = HapticRecoveryPolicy.State()
        let a1 = HapticRecoveryPolicy.reduce(state: &state, event: .ensure)
        XCTAssertTrue(a1.recreate && a1.start)

        _ = HapticRecoveryPolicy.reduce(state: &state, event: .stopped)
        XCTAssertFalse(state.engineRunning)

        state.activeLoopCount = 1
        let a2 = HapticRecoveryPolicy.reduce(state: &state, event: .becameActive)
        XCTAssertFalse(a2.recreate)
        XCTAssertTrue(a2.start && a2.notifyLoops)

        _ = HapticRecoveryPolicy.reduce(state: &state, event: .reset)
        let a3 = HapticRecoveryPolicy.reduce(state: &state, event: .audioSessionChanged)
        XCTAssertTrue(a3.recreate && a3.start && a3.notifyLoops)
    }

    // MARK: 7. 통합 피드 필터 · 정렬

    func testHighlightFeedBuilderFiltersAndOrders() {
        let now = Date()
        let m1 = UUID()
        let m2 = UUID()
        let url = URL(fileURLWithPath: "/tmp/test.mp4")
        let clips = [
            PlayableClip(id: UUID(), mediaID: m1, fileURL: url, title: "B", start: 20, end: 30, rating: 5, lastPlayedAt: now, isAuto: false),
            PlayableClip(id: UUID(), mediaID: m1, fileURL: url, title: "A", start: 5, end: 15, rating: 2, lastPlayedAt: now, isAuto: true),
            PlayableClip(id: UUID(), mediaID: m2, fileURL: url, title: "C", start: 0, end: 10, rating: 4, lastPlayedAt: now, isAuto: false),
        ]
        let meta: [UUID: HighlightFeedBuilder.MediaMeta] = [
            m1: .init(tags: ["태그1"], createdAt: now, lastPlayedAt: now),
            m2: .init(tags: ["태그2"], createdAt: now.addingTimeInterval(-10 * 86_400), lastPlayedAt: nil),
        ]

        XCTAssertEqual(HighlightFeedBuilder.build(clips: clips, mediaByID: meta, filter: .heatmapPeaks, order: .sequential).count, 1)
        XCTAssertEqual(HighlightFeedBuilder.build(clips: clips, mediaByID: meta, filter: .currentMedia(m1), order: .sequential).map(\.start), [5, 20])
        XCTAssertEqual(HighlightFeedBuilder.build(clips: clips, mediaByID: meta, filter: .topRated, order: .sequential).count, 2)
        XCTAssertEqual(HighlightFeedBuilder.build(clips: clips, mediaByID: meta, filter: .tag("태그2"), order: .sequential).map(\.mediaID), [m2])
    }

    // MARK: 8. 플레이어 회전 정책

    func testOrientationPolicy() {
        XCTAssertEqual(OrientationPolicy.mask(for: .lockedPortrait), .portrait)
        XCTAssertEqual(OrientationPolicy.mask(for: .free), [.portrait, .landscapeLeft, .landscapeRight])
        XCTAssertEqual(OrientationPolicy.toggled(currentIsLandscape: false), .forcedLandscape)
        XCTAssertEqual(OrientationPolicy.toggled(currentIsLandscape: true), .forcedPortrait)
        XCTAssertEqual(OrientationPolicy.mask(for: .forcedLandscape), [.landscapeLeft, .landscapeRight])
    }
}
