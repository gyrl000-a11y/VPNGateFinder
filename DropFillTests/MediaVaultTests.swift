import WebKit
import XCTest
@testable import DropFill

final class MediaVaultTests: XCTestCase {
    func testHeatmapRecordAndPeaks() {
        var b: [Int] = []
        HeatmapMath.record(HeatmapMath.bucket(for: 12), into: &b)   // 버킷 2
        XCTAssertEqual(b, [0, 0, 1])
        b = [0, 5, 6, 0, 0, 0, 2, 9, 1, 0, 0, 0, 0, 4]
        // 7(9), 2(6), 13(4) — 1(5)은 2와 너무 가까워서 제외
        XCTAssertEqual(HeatmapMath.peaks(b), [7, 2, 13])
        XCTAssertEqual(HeatmapMath.seconds(of: 7), 35)
        XCTAssertTrue(HeatmapMath.peaks([]).isEmpty)
    }

    func testPeakRangesMergeOverlaps() {
        var b = Array(repeating: 0, count: 40)
        b[10] = 9; b[14] = 8; b[30] = 5           // 50s, 70s, 150s
        let r = HeatmapMath.peakRanges(b, duration: 160)
        XCTAssertEqual(r.count, 2, "50초·70초 피크 구간은 겹쳐서 하나로")
        XCTAssertEqual(r[0], 45...95)
        XCTAssertEqual(r[1], 145...160, "영상 길이를 넘지 않음")
    }

    func testShufflerWeightAndRecentExclusion() {
        let now = Date()
        XCTAssertEqual(WeightedHighlightShuffler.weight(rating: 0, lastPlayedAt: now, now: now), 1.0, accuracy: 0.001)
        XCTAssertEqual(WeightedHighlightShuffler.weight(rating: 4, lastPlayedAt: nil, now: now), 4 * 8.5, accuracy: 0.001)
        XCTAssertEqual(WeightedHighlightShuffler.weight(rating: 2, lastPlayedAt: now.addingTimeInterval(-86_400 * 4), now: now),
                       2 * 2.0, accuracy: 0.01)

        let ids = (0..<5).map { _ in UUID() }
        let items = ids.enumerated().map { WeightedHighlightShuffler.Candidate(id: $1, rating: $0 + 1, lastPlayedAt: now) }
        // 직전 3개(마지막 3개 id)는 뽑히지 않음
        for r in stride(from: 0.0, to: 1.0, by: 0.05) {
            let p = WeightedHighlightShuffler.next(from: items, recent: Array(ids.suffix(3)), now: now, random: { r })
            XCTAssertTrue(p.map { [ids[0], ids[1]].contains($0.id) } ?? false)
        }
        // 가중치: 별점 2(id1)가 별점 1(id0)보다 두 배 → 0.5 근처에서 갈림
        XCTAssertEqual(WeightedHighlightShuffler.next(from: Array(items.prefix(2)), recent: [], now: now, random: { 0.3 })?.id, ids[0])
        XCTAssertEqual(WeightedHighlightShuffler.next(from: Array(items.prefix(2)), recent: [], now: now, random: { 0.4 })?.id, ids[1])
        // 전부 최근이면 그래도 하나는 고름
        XCTAssertNotNil(WeightedHighlightShuffler.next(from: Array(items.prefix(1)), recent: [ids[0]], now: now))
        XCTAssertNil(WeightedHighlightShuffler.next(from: [], recent: [], now: now))
    }

    @MainActor
    func testBundledAdblockRulesCompile() async throws {
        AdBlockRuleLoader.customDomains = ["ads.example.com", "bad domain!", "https://tracker.example.net/path"]
        defer { AdBlockRuleLoader.customDomains = [] }
        XCTAssertNotNil(AdBlockRuleLoader.bundledJSON(), "adblock_rules.json이 앱에 들어 있어야 함")
        XCTAssertFalse(AdBlockRuleLoader.combinedJSON().contains("|"), "WebKit 규칙은 | 를 지원하지 않음")
        XCTAssertNil(AdBlockRuleLoader.rule(forDomain: "bad domain!"))
        XCTAssertNotNil(AdBlockRuleLoader.rule(forDomain: "https://tracker.example.net/path"))
        let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "test.adblock", encodedContentRuleList: AdBlockRuleLoader.combinedJSON())
        XCTAssertNotNil(list)
    }

    func testSiteURLNormalize() {
        XCTAssertEqual(SiteURL.normalize("example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(SiteURL.normalize(" http://a.b/c ")?.absoluteString, "http://a.b/c")
        XCTAssertNil(SiteURL.normalize("javascript:alert(1)"))
        XCTAssertNil(SiteURL.normalize(""))
    }

    func testVPNHelpers() {
        XCTAssertTrue(VPNStatusMonitor.isTunnel("utun3"))
        XCTAssertTrue(VPNStatusMonitor.isTunnel("ipsec0"))
        XCTAssertFalse(VPNStatusMonitor.isTunnel("en0"))
        XCTAssertFalse(VPNStatusMonitor.isTunnel("pdp_ip0"))
        XCTAssertEqual(VPNStatusMonitor.launchURL(from: "VPN 켜기")?.absoluteString,
                       "shortcuts://run-shortcut?name=VPN%20%EC%BC%9C%EA%B8%B0")
        XCTAssertEqual(VPNStatusMonitor.launchURL(from: "someapp://connect")?.absoluteString, "someapp://connect")
        XCTAssertNil(VPNStatusMonitor.launchURL(from: "  "))
    }

    func testSiteExportDecodesPartialJSON() throws {
        let j = #"[{"url":"example.com"},{"title":"B","url":"b.com","requiresVPN":true,"tags":["x"]}]"#
        let list = try JSONDecoder().decode([SiteExport].self, from: Data(j.utf8))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].title, "")
        XCTAssertTrue(list[1].requiresVPN)
    }
}
