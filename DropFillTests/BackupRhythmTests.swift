import SwiftData
import XCTest
@testable import DropFill

final class BackupRhythmTests: XCTestCase {
    // MARK: 암호화 형식

    func testEncryptFormatAndRoundTrip() throws {
        let plain = Data("개인 기록 {\"a\":1}".utf8)
        let enc = try VaultBackupManager.encrypt(plain, password: "correct horse", iterations: 1000)
        XCTAssertEqual(enc[0], VaultBackupManager.version)
        XCTAssertEqual(enc.count, 1 + 16 + 12 + plain.count + 16, "[버전][Salt][Nonce][암호문][Tag]")
        XCTAssertEqual(try VaultBackupManager.decrypt(enc, password: "correct horse", iterations: 1000), plain)
        XCTAssertThrowsError(try VaultBackupManager.decrypt(enc, password: "wrong", iterations: 1000))
        var tampered = enc
        tampered[40] ^= 0xFF
        XCTAssertThrowsError(try VaultBackupManager.decrypt(tampered, password: "correct horse", iterations: 1000))
        XCTAssertThrowsError(try VaultBackupManager.decrypt(Data([1, 2, 3]), password: "x"))
        // 같은 내용도 매번 Salt·Nonce가 달라 결과가 다름
        XCTAssertNotEqual(try VaultBackupManager.encrypt(plain, password: "p", iterations: 1000),
                          try VaultBackupManager.encrypt(plain, password: "p", iterations: 1000))
    }

    @MainActor
    func testPayloadRestoreOverwriteAndMerge() throws {
        let schema = Schema(PrivateStore.models)
        let a = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let src = a.mainContext
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        src.insert(CycleRecord(startDate: base, endDate: base.addingTimeInterval(4 * 86_400), note: "메모"))
        src.insert(BookmarkSite(title: "A", urlString: "a.example", requiresVPN: true))
        src.insert(LibidoLog(kind: .partnerIntimacy, at: base, count: 1))
        let clip = MediaClip(mediaID: UUID(), label: "구간", startSec: 3, endSec: 9)
        src.insert(clip)
        src.insert(ChallengeSessionLog(category: "rhythmControl", title: "t", targetMinutes: 8))
        try src.save()

        let file = try VaultBackupManager.makeBackup(context: src, password: "pw123456")
        XCTAssertLessThan(file.count, 1_000_000)

        let b = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let dst = b.mainContext
        dst.insert(BookmarkSite(title: "기존", urlString: "old.example"))
        try dst.save()

        // 병합: 기존 유지 + 백업 추가, 두 번 해도 중복 안 생김
        try VaultBackupManager.restore(file, password: "pw123456", mode: .merge, context: dst)
        try VaultBackupManager.restore(file, password: "pw123456", mode: .merge, context: dst)
        XCTAssertEqual(try dst.fetch(FetchDescriptor<BookmarkSite>()).count, 2)
        XCTAssertEqual(try dst.fetch(FetchDescriptor<CycleRecord>()).first?.note, "메모")
        XCTAssertEqual(try dst.fetch(FetchDescriptor<MediaClip>()).first?.id, clip.id, "UUID 유지")
        XCTAssertEqual(try dst.fetch(FetchDescriptor<ChallengeSessionLog>()).count, 1)

        // 덮어쓰기: 기존 사이트는 사라짐
        try VaultBackupManager.restore(file, password: "pw123456", mode: .overwrite, context: dst)
        let sites = try dst.fetch(FetchDescriptor<BookmarkSite>())
        XCTAssertEqual(sites.map(\.title), ["A"])
        XCTAssertTrue(sites[0].requiresVPN)
        XCTAssertEqual(try dst.fetch(FetchDescriptor<LibidoLog>()).first?.kind, .partnerIntimacy)

        XCTAssertThrowsError(try VaultBackupManager.restore(file, password: "nope", mode: .merge, context: dst))
    }

    func testPKCE() {
        let (v, c) = GoogleDriveBackupService.pkcePair()
        XCTAssertGreaterThanOrEqual(v.count, 43)
        XCTAssertEqual(c.count, 43, "SHA256 32바이트 → base64url 43자")
        XCTAssertFalse(c.contains("=") || c.contains("+") || c.contains("/"))
    }

    // MARK: 리듬 커브

    func testRhythmCurves() {
        let g = RhythmCurve(preset: .gradualBuild, duration: 600)
        XCTAssertEqual(g.bpm(at: 0), 60, accuracy: 0.01)
        XCTAssertEqual(g.bpm(at: 300), 97.5, accuracy: 0.01)
        XCTAssertEqual(g.bpm(at: 600), 135, accuracy: 0.01)

        let w = RhythmCurve(preset: .waveInterval, duration: 600)
        XCTAssertEqual(w.bpm(at: 20), 115, accuracy: 0.01)
        XCTAssertEqual(w.bpm(at: 50), 60, accuracy: 0.01)
        XCTAssertEqual(w.bpm(at: 80), 115, accuracy: 0.01)

        let e = RhythmCurve(preset: .edgingBreak, duration: 600)
        XCTAssertEqual(e.bpm(at: 0), 80, accuracy: 0.01)
        XCTAssertEqual(e.bpm(at: 30), 102.5, accuracy: 0.01)
        XCTAssertTrue(e.isBreak(at: 65))
        XCTAssertEqual(e.bpm(at: 65), 0)
        XCTAssertFalse(e.isBreak(at: 85))

        var seq = [0.0, 0.5, 1.0, 0.25].makeIterator()
        let r = RhythmCurve(preset: .randomSurprise, duration: 60, random: { seq.next() ?? 0.5 })
        // 시각에 난수 하나(0 → 15초), 목표에 다음 난수(0.5 → 95 BPM), 그다음 45초에 75 BPM
        XCTAssertEqual(r.schedule[1], .init(at: 15, target: 95))
        XCTAssertEqual(r.schedule[2], .init(at: 45, target: 75))
        XCTAssertEqual(r.bpm(at: 15), 70, accuracy: 0.01, "바뀌는 순간은 이전 값에서 시작")
        XCTAssertEqual(r.bpm(at: 16.5), 82.5, accuracy: 0.01, "3초에 걸쳐 부드럽게")
        XCTAssertEqual(r.bpm(at: 18), 95, accuracy: 0.01, "3초 뒤 목표 도달")
        XCTAssertTrue(r.schedule.allSatisfy { (55...135).contains($0.target) })
    }

    // MARK: 하이라이트 순서·챌린지

    func testWeightedOrderCoversAllWithoutRepeats() {
        let file = URL(fileURLWithPath: "/tmp/x.mp4")
        let clips = (0..<6).map { i in
            PlayableClip(id: UUID(), mediaID: UUID(), fileURL: file, title: "\(i)", start: 0, end: 5, rating: i, lastPlayedAt: nil)
        }
        let order = HighlightSource.weightedOrder(clips, random: { 0.5 })
        XCTAssertEqual(order.count, 6)
        XCTAssertEqual(Set(order.map(\.id)), Set(clips.map(\.id)))
    }

    func testChallengeDirector() {
        let now = Date()
        // 비축 중이면 감각 리셋이 나옴 (첫 선택지)
        let c1 = SoloChallengeDirector.make(.init(tagLastWatched: [:], clipCount: 3, state: .energySave), now: now, random: { 0 })
        XCTAssertEqual(c1.category, .sensoryReset)
        XCTAssertTrue(c1.title.contains("영상 OFF"))
        // 클립이 없으면 큐레이션 믹스는 안 나옴
        for r in stride(from: 0.0, to: 1.0, by: 0.1) {
            let c = SoloChallengeDirector.make(.init(tagLastWatched: [:], clipCount: 0, state: .freeWindow), now: now, random: { r })
            XCTAssertNotEqual(c.category, .highlightMix)
        }
        // 큐레이션 믹스: 7일 넘게 안 본 태그를 고름
        let tags: [String: Date?] = ["최근": now, "오래됨": now.addingTimeInterval(-20 * 86_400)]
        let c2 = SoloChallengeDirector.make(.init(tagLastWatched: tags, clipCount: 5, state: .freeWindow), now: now, random: { 0 })
        XCTAssertEqual(c2.category, .highlightMix)
        XCTAssertEqual(c2.tag, "오래됨")
        XCTAssertTrue(c2.title.contains("20일 안 본"))

        let d = { (n: Int) in Calendar.current.date(byAdding: .day, value: -n, to: now)! }
        XCTAssertEqual(SoloChallengeDirector.streak([d(0), d(1), d(2), d(4)], now: now), 3)
        XCTAssertEqual(SoloChallengeDirector.streak([d(1), d(2)], now: now), 2, "오늘 아직 안 했어도 어제까지 이어지면 유지")
        XCTAssertEqual(SoloChallengeDirector.streak([d(3)], now: now), 0)
    }
}
