import CommonCrypto
import SwiftData
import XCTest
@testable import DropFill

/// v3.0: 영상 다운로더 · VPN 추천 · APEX CONTROL · 취소선 방지
final class V3Tests: XCTestCase {

    // MARK: 취소선

    func testMarkdownSafeEscapesRanges() {
        XCTAssertEqual(MarkdownSafe.escapeRanges("1~4주: 3초 / 5~8주"), "1\\~4주: 3초 / 5\\~8주")
        XCTAssertEqual(MarkdownSafe.escapeRanges("안녕~ 반가워"), "안녕~ 반가워", "뒤가 공백이면 그대로")
        let a = MarkdownSafe.attributed("0~24h, 24~48h")
        XCTAssertEqual(String(a.characters), "0~24h, 24~48h")
        XCTAssertFalse(a.runs.contains { $0.inlinePresentationIntent?.contains(.strikethrough) == true }, "취소선이 생기면 안 됨")
    }

    // MARK: HLS

    func testHLSMasterAndMediaPlaylist() throws {
        let base = URL(string: "https://cdn.example.com/v/master.m3u8")!
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="ko",DEFAULT=YES,URI="audio/ko.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="aud"
        360/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="aud"
        https://cdn2.example.com/1080/index.m3u8
        """
        let m = HLSPlaylist.parse(master, base: base)
        XCTAssertTrue(m.isMaster)
        XCTAssertEqual(m.sortedVariants.first?.height, 1080)
        XCTAssertEqual(m.sortedVariants.first?.url.absoluteString, "https://cdn2.example.com/1080/index.m3u8")
        XCTAssertEqual(m.sortedVariants.last?.url.absoluteString, "https://cdn.example.com/v/360/index.m3u8")
        XCTAssertEqual(m.audioRendition(for: m.variants[0])?.url.absoluteString, "https://cdn.example.com/v/audio/ko.m3u8")

        let media = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:7
        #EXT-X-MAP:URI="init.mp4"
        #EXT-X-KEY:METHOD=AES-128,URI="https://k.example.com/key?id=1",IV=0x000102030405060708090a0b0c0d0e0f
        #EXTINF:6.0,
        seg7.m4s
        #EXT-X-KEY:METHOD=AES-128,URI="key2"
        #EXTINF:4.5,
        seg8.m4s
        #EXT-X-ENDLIST
        """
        let p = HLSPlaylist.parse(media, base: URL(string: "https://cdn.example.com/v/1080/index.m3u8")!)
        XCTAssertFalse(p.isMaster)
        XCTAssertTrue(p.endList)
        XCTAssertEqual(p.segments.count, 2)
        XCTAssertEqual(p.segments[0].sequence, 7)
        XCTAssertEqual(p.segments[1].sequence, 8)
        XCTAssertEqual(p.totalDuration, 10.5, accuracy: 0.001)
        XCTAssertEqual(p.initSegment?.absoluteString, "https://cdn.example.com/v/1080/init.mp4")
        XCTAssertEqual(p.segments[0].key?.iv?.count, 16)
        XCTAssertNil(p.segments[1].key?.iv, "IV가 없으면 순번으로 만듦")
        XCTAssertEqual(p.segments[1].key?.uri?.absoluteString, "https://cdn.example.com/v/1080/key2")
        XCTAssertFalse(p.usesDRM)
    }

    func testHLSDetectsDRM() {
        let fairplay = """
        #EXTM3U
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://abc",KEYFORMAT="com.apple.streamingkeydelivery",KEYFORMATVERSIONS="1"
        #EXTINF:6,
        a.ts
        """
        XCTAssertTrue(HLSPlaylist.parse(fairplay, base: URL(string: "https://x.example/a.m3u8")!).usesDRM)
    }

    func testHLSByteRangeAndAttributes() {
        let text = """
        #EXTM3U
        #EXTINF:4,
        #EXT-X-BYTERANGE:1000@0
        all.ts
        #EXTINF:4,
        #EXT-X-BYTERANGE:500
        all.ts
        """
        let p = HLSPlaylist.parse(text, base: URL(string: "https://x.example/a.m3u8")!)
        XCTAssertEqual(p.segments[0].range, .init(length: 1000, offset: 0))
        XCTAssertEqual(p.segments[1].range, .init(length: 500, offset: 1000), "오프셋이 없으면 앞 조각 바로 뒤")
        XCTAssertEqual(p.segments[1].range?.header, "bytes=1000-1499")
        let a = HLSPlaylist.attributes(#"BANDWIDTH=1,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=1x2"#)
        XCTAssertEqual(a["CODECS"], "avc1.4d401f,mp4a.40.2", "따옴표 안 쉼표는 나누지 않음")
        XCTAssertEqual(a["RESOLUTION"], "1x2")
    }

    func testAES128Decrypt() {
        let key = Data((0..<16).map { UInt8($0) })
        let iv = HLSPlaylist.defaultIV(sequence: 7)
        XCTAssertEqual(iv.count, 16)
        XCTAssertEqual(iv.last, 7)
        let plain = Data("세그먼트 데이터 TS 0x47".utf8)
        var out = Data(count: plain.count + 16)
        let cap = out.count
        var moved = 0
        _ = out.withUnsafeMutableBytes { o in
            plain.withUnsafeBytes { i in key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        k.baseAddress, 16, v.baseAddress, i.baseAddress, plain.count, o.baseAddress, cap, &moved)
            } } }
        }
        out.count = moved
        XCTAssertEqual(HLSPlaylist.decryptAES128(out, key: key, iv: iv), plain)
        XCTAssertNil(HLSPlaylist.decryptAES128(out, key: Data(count: 5), iv: iv))
    }

    func testContainerSniffAndTSCheck() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var ts = Data(count: 188 * 3)
        ts[0] = 0x47; ts[188] = 0x47; ts[376] = 0x47
        let t = dir.appendingPathComponent("a.bin")
        try ts.write(to: t)
        XCTAssertEqual(RobustMediaDownloader.container(of: t), .ts)
        var mp4 = Data([0, 0, 0, 24]) + Data("ftypisom".utf8)
        mp4.append(Data(count: 20))
        let m = dir.appendingPathComponent("b.bin")
        try mp4.write(to: m)
        XCTAssertEqual(RobustMediaDownloader.container(of: m), .fmp4)
        let html = dir.appendingPathComponent("c.bin")
        try Data("<!DOCTYPE html><html>403</html>".utf8).write(to: html)
        XCTAssertThrowsError(try RobustMediaDownloader.finalizeSingleFile(html), "403 HTML 페이지를 영상으로 저장하면 안 됨")
    }

    func testDetectedMediaClassify() {
        XCTAssertEqual(DetectedMedia.classify(URL(string: "https://a.b/x/master.m3u8?t=1")!, mime: ""), .hls)
        XCTAssertEqual(DetectedMedia.classify(URL(string: "https://a.b/play")!, mime: "application/vnd.apple.mpegurl"), .hls)
        XCTAssertEqual(DetectedMedia.classify(URL(string: "blob:https://a.b/123")!, mime: ""), .blob)
        XCTAssertEqual(DetectedMedia.classify(URL(string: "https://a.b/v.mp4")!, mime: "video/mp4"), .file)
    }

    func testCookieMatching() {
        let c = HTTPCookie(properties: [.domain: ".example.com", .path: "/", .name: "s", .value: "1", .secure: "TRUE"])!
        XCTAssertTrue(NativeFetcher.matches(c, URL(string: "https://cdn.example.com/a.ts")!))
        XCTAssertFalse(NativeFetcher.matches(c, URL(string: "http://cdn.example.com/a.ts")!), "secure 쿠키는 https만")
        XCTAssertFalse(NativeFetcher.matches(c, URL(string: "https://example.org/a.ts")!))
        let req = NativeFetcher(cookies: [c], headers: ["Referer": "https://example.com/p"]).request(URL(string: "https://example.com/v.mp4")!)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Referer"), "https://example.com/p")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Cookie"), "s=1")
    }

    // MARK: 브라우저 · VPN

    func testAddressInput() {
        XCTAssertEqual(AddressInput.resolve("example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(AddressInput.resolve("https://a.b/c")?.absoluteString, "https://a.b/c")
        XCTAssertEqual(AddressInput.resolve("드랍 일정 확인")?.host, "www.google.com")
        XCTAssertTrue(AddressInput.resolve("swift 6.2 release")?.absoluteString.contains("search?q=") == true, "공백이 있으면 검색")
        XCTAssertNil(AddressInput.resolve("   "))
    }

    func testVPNGateParseAndRecommend() {
        let cfg = Data("client\ndev tun\nproto tcp\nremote 203.0.113.9 1443\n".utf8).base64EncodedString()
        let csv = """
        *vpn_servers
        #HostName,IP,Score,Ping,Speed,CountryLong,CountryShort,NumVpnSessions,Uptime,TotalUsers,TotalTraffic,LogType,Operator,Message,OpenVPN_ConfigData_Base64
        jp1,203.0.113.9,100,10,50000000,Japan,JP,10,100,1,1,2weeks,op,msg,\(cfg)
        us1,198.51.100.1,90,80,200000000,United States,US,50,100,1,1,2weeks,op,msg,\(cfg)
        kr1,192.0.2.1,80,0,90000000,Korea Republic of,KR,5,100,1,1,2weeks,op,msg,\(cfg)
        slow,192.0.2.2,80,5,5000000,Korea Republic of,KR,1,100,1,1,2weeks,op,msg,\(cfg)
        *
        """
        let list = VPNGateParser.parse(csv)
        XCTAssertEqual(list.count, 4)
        XCTAssertEqual(list[0].flag, "🇯🇵")
        XCTAssertEqual(list[0].endpoint?.port, 1443)
        XCTAssertEqual(list[0].endpoint?.proto, "tcp")
        let scores = VPNGateParser.recommendScores(list)
        XCTAssertNil(scores["kr1192.0.2.1"], "Ping 0(응답 없음)은 추천에서 빠짐")
        XCTAssertNil(scores["slow192.0.2.2"], "10 Mbps 이하는 빠짐")
        XCTAssertEqual(scores.count, 2)
        // jp: 속도 0 + 핑 1×0.3 + 접속자 1×0.2 = 0.5 / us: 속도 1×0.5 + 0 + 0 = 0.5 → 같은 점수
        XCTAssertEqual(scores[list[0].id]!, 0.5, accuracy: 0.0001)
        XCTAssertEqual(scores[list[1].id]!, 0.5, accuracy: 0.0001)
    }

    func testProxyListParse() {
        let l = ProxyCandidate.parseList("203.0.113.5:1080\nsocks5://198.51.100.7:8080, bad, 1.2.3.4:99999\n203.0.113.5:1080")
        XCTAssertEqual(l.map(\.id), ["203.0.113.5:1080", "198.51.100.7:8080"])
    }

    // MARK: APEX 센서 계산

    func testHoverGestures() {
        var d = HoverGestureDetector()
        // 손바닥 멈춤 1.5초 → 정지
        var got: [HoverGesture] = []
        for i in 0..<60 { if let g = d.feed(t: Double(i) * 0.033, x: 0.5) { got.append(g) } }
        XCTAssertEqual(got, [.hold])
        _ = d.feed(t: 2, x: nil)
        // 왼쪽 → 오른쪽 0.4초
        got = []
        for i in 0..<12 { if let g = d.feed(t: 3 + Double(i) * 0.033, x: 0.1 + Double(i) * 0.06) { got.append(g) } }
        XCTAssertEqual(got, [.swipeRight])
        _ = d.feed(t: 4, x: nil)
        got = []
        for i in 0..<12 { if let g = d.feed(t: 5 + Double(i) * 0.033, x: 0.9 - Double(i) * 0.06) { got.append(g) } }
        XCTAssertEqual(got, [.swipeLeft])
        // 짧게 스치는 잡음은 무시
        _ = d.feed(t: 6, x: nil)
        XCTAssertNil(d.feed(t: 7, x: 0.5))
        XCTAssertNil(d.feed(t: 7.03, x: nil))
    }

    func testHoverPresenceIgnoresFaceAndFindsHand() {
        func pts(_ z: Double, _ x: Double, _ n: Int) -> [(z: Double, x: Double)] { (0..<n).map { _ in (z, x) } }
        var t = HoverPresenceTracker()
        let face = pts(0.30, 0.5, 300)            // 화면을 보는 얼굴 30cm (전체 1000점 중 30%)
        // 처음 2초는 배경만 익힘
        XCTAssertFalse(t.feed(t: 0, points: face, samples: 1000).present)
        XCTAssertFalse(t.feed(t: 1.9, points: face, samples: 1000).present)
        XCTAssertFalse(t.feed(t: 2.5, points: face, samples: 1000).present, "얼굴은 손이 아님")
        // 얼굴보다 10cm 가까운 손 (오른쪽)
        let r = t.feed(t: 3, points: face + pts(0.20, 0.8, 50), samples: 1000)
        XCTAssertTrue(r.present)
        XCTAssertEqual(r.x, 0.8, accuracy: 0.01)
        XCTAssertEqual(r.nearest ?? 0, 0.20, accuracy: 0.001)
        XCTAssertFalse(t.feed(t: 3.2, points: face, samples: 1000).present)

        var u = HoverPresenceTracker()
        XCTAssertFalse(u.feed(t: 0, points: [], samples: 1000).present)
        XCTAssertFalse(u.feed(t: 3, points: pts(0.45, 0.5, 100), samples: 1000).present, "35cm보다 멀면 손 아님")
        XCTAssertTrue(u.feed(t: 3.1, points: pts(0.22, 0.3, 100), samples: 1000).present, "배경이 없으면 가까운 손만으로 인식")
        XCTAssertFalse(u.feed(t: 3.2, points: pts(0.22, 0.3, 5), samples: 1000).present, "너무 작은 점은 잡음")
    }

    func testCadenceFFT() throws {
        // 1.5Hz(90 BPM) 흔들림 + 잡음
        let samples = (0..<512).map { i in 0.3 * sin(2 * .pi * 1.5 * Double(i) / 100) + Double.random(in: -0.03...0.03) }
        let r = try XCTUnwrap(CadenceMath.dominantBPM(samples))
        XCTAssertEqual(r.bpm, 90, accuracy: 3)
        XCTAssertNil(CadenceMath.dominantBPM(Array(repeating: 0.0, count: 512)), "가만히 있으면 측정 안 함")
    }

    func testGazeDwell() {
        var g = GazeDwellDetector()
        XCTAssertNil(g.feed(t: 0, zone: .topLeft))
        XCTAssertNil(g.feed(t: 1.0, zone: .topLeft))
        XCTAssertEqual(g.feed(t: 1.6, zone: .topLeft), .topLeft)
        XCTAssertNil(g.feed(t: 3, zone: .topLeft), "한 번만")
        XCTAssertNil(g.feed(t: 3.1, zone: .topRight))
    }

    func testPhaseAccumulatorNoJump() {
        var a = MotionGeometryMath.PhaseAccumulator()
        a.setBPM(60, at: 0)
        XCTAssertEqual(a.phase(at: 2), 2, accuracy: 1e-9)
        let before = a.phase(at: 2.5)
        a.setBPM(120, at: 2.5)
        XCTAssertEqual(a.phase(at: 2.5), before, accuracy: 1e-9, "BPM을 바꿔도 위상이 튀지 않음")
        XCTAssertEqual(a.phase(at: 3.5), before + 2, accuracy: 1e-9)
        let b0 = MotionGeometryMath.breath(at: 0), b1 = MotionGeometryMath.breath(at: 2.8), b2 = MotionGeometryMath.breath(at: 9.8)
        XCTAssertEqual(b0.scale, 0.2, accuracy: 0.01)
        XCTAssertEqual(b1.scale, 1.0, accuracy: 0.01, "두 번째 들숨 끝")
        XCTAssertEqual(b2.scale, 0.2, accuracy: 0.01, "7초 날숨 끝")
    }

    // MARK: 페이스 메이커 음악 맞춤

    func testTempoEstimateFindsBeatAndPhase() throws {
        // 120 BPM(0.5초마다) 박이 0.2초부터 있는 온셋 곡선, 10ms 간격 30초
        let hop = 0.01
        var env = [Double](repeating: 0, count: 3000)
        var t = 0.2
        while t < 30 { env[Int((t / hop).rounded())] = 1; t += 0.5 }
        let r = try XCTUnwrap(TempoMath.estimate(envelope: env, hop: hop))
        XCTAssertEqual(r.bpm, 120, accuracy: 1.5)
        XCTAssertEqual(r.firstBeat, 0.2, accuracy: 0.03)
        XCTAssertNil(TempoMath.estimate(envelope: [0, 0, 0], hop: hop))
        // 소리 크기가 갑자기 커지는 곳만 남음
        let samples = [Float](repeating: 0, count: 2048) + [Float](repeating: 0.8, count: 2048)
        let onset = TempoMath.onsetEnvelope(samples)
        XCTAssertEqual(onset.firstIndex { $0 > 1 }.map { $0 >= 6 && $0 <= 9 }, true)
    }

    @MainActor
    func testPacerFixedAndMusicTempo() {
        let p = RhythmPacerEngine(preset: .waveInterval, durationMin: 8)
        p.source = .custom
        p.customBPM = 100
        XCTAssertEqual(p.fixedBPM, 100)
        p.rateFactor = 1.5
        XCTAssertEqual(p.fixedBPM, 150, "1.5배속이면 박자도 1.5배")
        p.source = .music
        p.musicBPM = 120
        p.rateFactor = 1
        XCTAssertEqual(p.fixedBPM, 120)
        p.musicFirstBeat = 0.25
        p.alignToVideo(time: 0.25)   // 딱 박 위치 → 다음 박까지 한 박
        p.alignToVideo(time: 0.45)   // 박 지나 0.2초 → 다음 박까지 0.3초
        XCTAssertEqual(ChallengeMedia.allCases.count, 5)
        XCTAssertEqual(PacerColors.options.first?.name, "자동")
    }

    // MARK: APEX 규칙

    @MainActor
    func testLockoutRuleInsertsEdgesBeforeRelease() {
        let c = ApexCourse(id: "t", title: "T", subtitle: "", caption: "", mode: .solo,
                           steps: [CourseStep(.releaseUnlocked, 60)], rules: [.lockoutNEdges])
        let e = ApexSessionEngine(course: c, rules: [.lockoutNEdges], cadenceOn: false)
        e.start()
        defer { e.stop() }
        XCTAssertEqual(e.phase, .edgeSprint, "엣지 5번 전에는 마무리가 잠김")
        XCTAssertNotNil(e.notice)
    }

    @MainActor
    func testEarlyPonrPenaltyAndHold() {
        let c = ApexCourse(id: "t", title: "T", subtitle: "", caption: "", mode: .solo,
                           steps: [CourseStep(.pistonDrive, 600), CourseStep(.releaseUnlocked, 60)])
        let e = ApexSessionEngine(course: c, rules: [.earlyPonrPenalty], cadenceOn: false)
        e.start()
        defer { e.stop() }
        let planned = e.plannedSeconds
        e.handle(.ponr)
        XCTAssertEqual(e.phase, .hardStop)
        XCTAssertEqual(e.earlyPonr, 1)
        XCTAssertEqual(e.plannedSeconds, planned + 120, "2분 벌칙 블록")
        XCTAssertEqual(e.targetBPM, 0)
    }

    @MainActor
    func testPartnerGesturesAndTempo() {
        let c = ApexCourse(id: "t", title: "T", subtitle: "", caption: "", mode: .partner,
                           steps: [CourseStep(.catRocking, 300, bpm: 70), CourseStep(.releaseUnlocked, 60)])
        let e = ApexSessionEngine(course: c, rules: [], cadenceOn: false)
        e.start()
        defer { e.stop() }
        XCTAssertEqual(e.targetBPM, 70)
        e.handle(.swipeRight)
        XCTAssertEqual(e.phase, .herClimaxLock)
        XCTAssertEqual(e.lockedBPM, 70, "지금 속도를 그대로 고정")
        e.handle(.swipeLeft)
        XCTAssertEqual(e.phase, .aftershockGlide)
        e.handle(.hold)
        XCTAssertEqual(e.phase, .rescueStaticGrind)

        let s = ApexSessionEngine(course: ProtocolPresets.solo[0], rules: [], cadenceOn: false)
        s.start()
        defer { s.stop() }
        let bpm = s.targetBPM
        s.handle(.swipeRight)
        XCTAssertEqual(s.targetBPM, bpm + 15)
    }

    func testPresetsHaveBothModesAndAllPhases() {
        XCTAssertEqual(ProtocolPresets.solo.count, 4)
        XCTAssertEqual(ProtocolPresets.partner.count, 4)
        XCTAssertEqual(ApexPhase.allCases.count, 12)
        XCTAssertEqual(HardcoreRule.allCases.count, 7)
        for c in ProtocolPresets.solo + ProtocolPresets.partner {
            XCTAssertEqual(c.steps.last?.phase, .releaseUnlocked, "\(c.title)는 마무리로 끝나야 함")
        }
        for p in ApexPhase.allCases { XCTAssertFalse(p.caption.isEmpty) }
        // 소자막 사전에 APEX 용어가 있어야 함
        for t in ["에어 호버", "매트리스 리듬 감시", "시선 고정", "생리학적 한숨", "1-nit 디머", "PONR"] {
            XCTAssertNotNil(PlainLanguageGuide.entry(t), t)
        }
    }

    // MARK: 저장소 · 백업

    @MainActor
    func testApexBackupRoundTripAndLegacySchema() throws {
        let schema = Schema(PrivateStore.models)
        let a = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let r = TrainingSessionRecord()
        r.courseTitle = "IRON VAULT"
        r.edges = 6
        r.rulesRaw = ["LOCKOUT_N_EDGES"]
        a.mainContext.insert(r)
        let c = CustomCourseModel()
        c.title = "내 코스"
        c.steps = [CourseStep(.catRocking, 120), CourseStep(.releaseUnlocked, 60)]
        c.rules = [.sheFirstLockout]
        a.mainContext.insert(c)
        // 예전 AI 기록 줄이 있어도 백업에는 안 들어감
        a.mainContext.insert(ScenarioPreset())
        try a.mainContext.save()

        let file = try VaultBackupManager.makeBackup(context: a.mainContext, password: "pw123456")
        let b = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let p = try VaultBackupManager.restore(file, password: "pw123456", mode: .merge, context: b.mainContext)
        XCTAssertEqual(p.apexSessions.count, 1)
        XCTAssertEqual(try b.mainContext.fetch(FetchDescriptor<TrainingSessionRecord>()).first?.edges, 6)
        let cc = try XCTUnwrap(try b.mainContext.fetch(FetchDescriptor<CustomCourseModel>()).first)
        XCTAssertEqual(cc.steps.map(\.phase), [.catRocking, .releaseUnlocked])
        XCTAssertEqual(cc.rules, [.sheFirstLockout])
        XCTAssertTrue(try b.mainContext.fetch(FetchDescriptor<ScenarioPreset>()).isEmpty)
    }

    func testOldV26BackupWithAIFieldsStillDecodes() throws {
        let json = #"{"app":"DropFill","cycles":[],"scenarios":[{"id":"7A1F0E0E-0000-0000-0000-000000000000","title":"x"}],"chatMessages":[]}"#
        let p = try JSONDecoder().decode(BackupPayload.self, from: Data(json.utf8))
        XCTAssertEqual(p.recordCount, 0, "없앤 AI 칸은 무시")
    }

    func testStorageSizeAndFormat() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(count: 50_000).write(to: dir.appendingPathComponent("sub/a.bin"))
        XCTAssertGreaterThanOrEqual(StorageJanitor.size(of: dir), 50_000)
        XCTAssertEqual(StorageJanitor.size(of: dir.appendingPathComponent("none")), 0)
        XCTAssertTrue(StorageJanitor.leftoverFolders.contains { $0.path.hasSuffix("Vault/AIModels") })
    }
}
