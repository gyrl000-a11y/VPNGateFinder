import AVFoundation
import XCTest
@testable import DropFill

/// v3.2: 드랍 카운트다운(서버 시간) · 에어 호버 민감도 · 스피커 무음 안전장치
final class V32Tests: XCTestCase {

    // MARK: 서버 시간

    func testParseHTTPDate() {
        let d = ServerTimeMath.parseHTTPDate("Sun, 06 Nov 1994 08:49:37 GMT")
        XCTAssertEqual(d, Date(timeIntervalSince1970: 784_111_777))
        XCTAssertNil(ServerTimeMath.parseHTTPDate("어제"))
    }

    /// 서버가 기기보다 2.3초 빠를 때, 초 단위로 잘린 Date 헤더 6개로 ±0.2초 안까지 맞춤
    func testServerOffsetNarrowsWithSamples() {
        let trueOffset = 2.3
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var samples: [ServerTimeMath.Sample] = []
        for i in 0..<6 {
            let sent = base.addingTimeInterval(Double(i) * 0.27)
            let received = sent.addingTimeInterval(0.08)
            let stamped = sent.addingTimeInterval(0.04).timeIntervalSince1970 + trueOffset
            samples.append(.init(sent: sent, received: received, serverDate: Date(timeIntervalSince1970: floor(stamped))))
        }
        let e = ServerTimeMath.estimate(samples)
        XCTAssertNotNil(e)
        XCTAssertEqual(e!.offset, trueOffset, accuracy: 0.2)
        XCTAssertLessThan(e!.error, 0.2)
    }

    func testServerOffsetFallsBackWhenServersDisagree() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        // 두 서버 시계가 3초 차이: 구간이 안 겹쳐도 값은 나옴
        let a = ServerTimeMath.Sample(sent: base, received: base.addingTimeInterval(0.1), serverDate: base.addingTimeInterval(1))
        let b = ServerTimeMath.Sample(sent: base.addingTimeInterval(0.5), received: base.addingTimeInterval(0.6),
                                      serverDate: base.addingTimeInterval(4))
        let e = ServerTimeMath.estimate([a, b])
        XCTAssertNotNil(e)
        XCTAssertGreaterThan(e!.error, 0.5)
        XCTAssertNil(ServerTimeMath.estimate([]))
    }

    // MARK: 드랍 일정

    private var seoul: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return c
    }

    func testNextDropAndPhase() {
        let cal = seoul
        // 2026-12-03(목) 10:59:30 → 목요일 11:00 드랍까지 30초
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10, minute: 59, second: 30))!
        let thursday = 5
        let next = DropSchedule.next(after: now, weekday: thursday, minutes: 11 * 60, calendar: cal)
        XCTAssertEqual(next, cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 11)))
        XCTAssertEqual(DropSchedule.phase(now: now, weekday: thursday, minutes: 660, calendar: cal), .upcoming(30))

        // 시작 2분 뒤는 '시작됨', 다음 주로 넘기지 않음
        let after = now.addingTimeInterval(150)
        XCTAssertEqual(DropSchedule.phase(now: after, weekday: thursday, minutes: 660, calendar: cal), .started(120))
        // 10분이 지나면 다음 주까지 남은 시간
        if case .upcoming(let r)? = DropSchedule.phase(now: now.addingTimeInterval(30 + 11 * 60), weekday: thursday, minutes: 660, calendar: cal) {
            XCTAssertEqual(r, 7 * 86_400 - 11 * 60, accuracy: 1)
        } else {
            XCTFail("다음 주 드랍이어야 함")
        }
    }

    func testCountdownFormat() {
        XCTAssertEqual(DropSchedule.format(9.44), "9.4초")
        XCTAssertEqual(DropSchedule.format(12 * 60 + 3), "12:03")
        XCTAssertEqual(DropSchedule.format(5 * 3600 + 3 * 60 + 12), "5:03:12")
        XCTAssertEqual(DropSchedule.format(2 * 86_400 + 3 * 3600 + 4), "2일 03:00:04")
        XCTAssertEqual(DropSchedule.format(-3), "0.0초")
    }

    // MARK: 에어 호버 민감도

    func testHoverTuningClampsAndApplies() {
        let t = HoverTuning(holdSeconds: 0.2, maxCM: 90, swipeDistance: 0.1)
        XCTAssertEqual(t.holdSeconds, HoverTuning.holdRange.lowerBound)
        XCTAssertEqual(t.maxCM, HoverTuning.maxCMRange.upperBound)
        XCTAssertEqual(t.swipeDistance, HoverTuning.swipeRange.lowerBound)

        var d = HoverGestureDetector(), tr = HoverPresenceTracker()
        HoverTuning(holdSeconds: 2, maxCM: 30, swipeDistance: 0.4).apply(to: &d, tracker: &tr)
        XCTAssertEqual(d.holdSeconds, 2)
        XCTAssertEqual(d.swipeDistance, 0.4)
        XCTAssertEqual(tr.maxDistance, 0.30, accuracy: 0.0001)

        let ud = UserDefaults(suiteName: "V32Tests")!
        ud.removePersistentDomain(forName: "V32Tests")
        XCTAssertEqual(HoverTuning.load(ud), HoverTuning())
        ud.set(1.0, forKey: HoverTuning.holdKey)
        XCTAssertEqual(HoverTuning.load(ud).holdSeconds, 1.0)
    }

    /// 멈춤 시간을 1초로 줄이면 1.2초 멈춤도 '정지'로 잡힘 (기본 1.5초면 안 잡힘)
    func testShorterHoldFiresSooner() {
        func fires(hold: Double) -> Bool {
            var d = HoverGestureDetector()
            d.holdSeconds = hold
            var got = false
            for i in 0...12 { if d.feed(t: Double(i) * 0.1, x: 0.5) == .hold { got = true } }
            return got
        }
        XCTAssertTrue(fires(hold: 1.0))
        XCTAssertFalse(fires(hold: 1.5))
    }

    // MARK: 스피커 무음 안전장치

    func testSpeakerGuardRoute() {
        XCTAssertTrue(SpeakerGuard.isPrivate(ports: [.headphones]))
        XCTAssertTrue(SpeakerGuard.isPrivate(ports: [.bluetoothA2DP]))
        XCTAssertFalse(SpeakerGuard.isPrivate(ports: [.builtInSpeaker]))
        XCTAssertFalse(SpeakerGuard.isPrivate(ports: [.airPlay]))
        XCTAssertFalse(SpeakerGuard.isPrivate(ports: []))
        XCTAssertFalse(SpeakerGuard.isPrivate(ports: [.headphones, .builtInSpeaker]), "하나라도 스피커면 무음")

        XCTAssertTrue(SpeakerGuard.shouldMute(enabled: true, headphones: false))
        XCTAssertFalse(SpeakerGuard.shouldMute(enabled: true, headphones: true))
        XCTAssertFalse(SpeakerGuard.shouldMute(enabled: false, headphones: false))
    }
}
