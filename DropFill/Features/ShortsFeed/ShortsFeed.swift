import AVFoundation
import Observation
import SwiftData
import SwiftUI
import UIKit

/// 저장한 A-B 구간 + 히트맵 피크 구간을 하나의 목록으로
enum HighlightSource {
    static func build(items: [VaultMediaItem], clips: [MediaClip], heatmaps: [MediaWatchHeatmap]) -> [PlayableClip] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = clips.compactMap { c -> PlayableClip? in
            guard let m = byID[c.mediaID] else { return nil }
            return PlayableClip(id: c.id, mediaID: m.id, fileURL: m.fileURL, title: c.label.isEmpty ? m.title : c.label,
                                start: c.startSec, end: c.endSec, rating: c.rating, lastPlayedAt: c.lastPlayedAt)
        }
        for h in heatmaps {
            guard let m = byID[h.mediaID] else { continue }
            let mine = out.filter { $0.mediaID == m.id }
            for r in HeatmapMath.peakRanges(h.buckets, duration: m.durationSec)
            where !mine.contains(where: { $0.start < r.upperBound && r.lowerBound < $0.end }) {   // 저장한 구간과 겹치면 생략
                out.append(PlayableClip(id: UUID(), mediaID: m.id, fileURL: m.fileURL, title: m.title,
                                        start: r.lowerBound, end: r.upperBound, rating: m.rating,
                                        lastPlayedAt: m.lastPlayedAt, isAuto: true))
            }
        }
        return out
    }

    /// 가중치 셔플로 전체 순서 만들기 (고평점·오래 안 본 것 먼저, 직전 3개 제외 규칙 유지)
    static func weightedOrder(_ clips: [PlayableClip], now: Date = Date(),
                              random: () -> Double = { Double.random(in: 0..<1) }) -> [PlayableClip] {
        var left = clips
        var order: [PlayableClip] = []
        var recent: [UUID] = []
        while !left.isEmpty {
            let cands = left.map { WeightedHighlightShuffler.Candidate(id: $0.id, rating: $0.rating, lastPlayedAt: $0.lastPlayedAt) }
            guard let p = WeightedHighlightShuffler.next(from: cands, recent: recent, now: now, random: random),
                  let i = left.firstIndex(where: { $0.id == p.id }) else { break }
            order.append(left.remove(at: i))
            recent.append(p.id)
        }
        return order
    }
}

/// 통합 세로 피드 필터·정렬 계산 (순수 함수, 단위 테스트 가능)
enum HighlightFeedBuilder {
    enum FeedFilter: Hashable {
        case all
        case heatmapPeaks
        case currentMedia(UUID)
        case topRated
        case recent
        case staleClips
        case tag(String)
    }

    enum OrderMode: String, CaseIterable, Hashable {
        case weightedShuffle = "가중치 셔플"
        case sequential = "순서대로"
    }

    struct MediaMeta {
        var tags: [String]
        var createdAt: Date
        var lastPlayedAt: Date?
    }

    nonisolated static func build(
        clips: [PlayableClip],
        mediaByID: [UUID: MediaMeta],
        filter: FeedFilter,
        order: OrderMode,
        now: Date = Date(),
        random: () -> Double = { Double.random(in: 0..<1) }
    ) -> [PlayableClip] {
        var filtered = clips
        switch filter {
        case .all:
            break
        case .heatmapPeaks:
            filtered = filtered.filter(\.isAuto)
        case .currentMedia(let id):
            filtered = filtered.filter { $0.mediaID == id }
        case .topRated:
            filtered = filtered.filter { $0.rating >= 4 }
        case .recent:
            let weekAgo = now.addingTimeInterval(-7 * 86_400)
            filtered = filtered.filter { (mediaByID[$0.mediaID]?.createdAt ?? .distantPast) > weekAgo }
        case .staleClips:
            let weekAgo = now.addingTimeInterval(-7 * 86_400)
            let stale = filtered.filter { ($0.lastPlayedAt ?? mediaByID[$0.mediaID]?.lastPlayedAt ?? .distantPast) < weekAgo }
            if !stale.isEmpty { filtered = stale }
        case .tag(let t):
            filtered = filtered.filter { mediaByID[$0.mediaID]?.tags.contains(t) ?? false }
        }

        switch order {
        case .weightedShuffle:
            return HighlightSource.weightedOrder(filtered, now: now, random: random)
        case .sequential:
            return filtered.sorted {
                if $0.mediaID != $1.mediaID { return $0.title < $1.title }
                return $0.start < $1.start
            }
        }
    }
}

/// 세로 피드용 AVPlayer 슬롯 풀 (앞뒤 2칸 미리 준비)
@MainActor
@Observable
final class ShortsPlayerPool: ObservableObject {
    /// 준비된 플레이어가 바뀌면 그 칸만 다시 그리도록 추적
    private var slots: [Int: AVPlayer] = [:]
    @ObservationIgnored private var observers: [Int: Any] = [:]
    /// 칸마다 아이템 준비(.readyToPlay) 관찰: 준비되면 구간 시작으로 탐색 → 탐색이 끝나면 지금 칸이면 재생
    @ObservationIgnored private var readyObs: [Int: NSKeyValueObservation] = [:]
    @ObservationIgnored private var items: [PlayableClip] = []
    private(set) var current = 0
    var loopClip = true
    var muted = false { didSet { slots.values.forEach { $0.isMuted = muted } } }
    var baseRate: Double = 1.0 {
        didSet {
            slots.values.forEach { $0.defaultRate = rate }
            if !paused, let p = slots[current], p.timeControlStatus != .paused { p.rate = rate }
        }
    }
    var boost = false {
        didSet {
            slots.values.forEach { $0.defaultRate = rate }   // play()가 이 배속으로 시작
            if !paused, let p = slots[current], p.timeControlStatus != .paused { p.rate = rate }
        }
    }
    private var rate: Float { Float(boost ? max(baseRate, ABPlayerModel.boostRate) : baseRate) }
    private(set) var paused = false
    private(set) var clipProgress: Double = 0
    @ObservationIgnored var onAdvance: (() -> Void)?
    /// 현재 칸 기준으로 미리 준비해 둘 앞뒤 칸 수
    static let window = 2

    func setItems(_ list: [PlayableClip]) {
        for i in Array(slots.keys) { release(i) }
        items = list
        current = 0
        clipProgress = 0
        if !list.isEmpty { focus(0) }
    }

    func player(for i: Int) -> AVPlayer? { slots[i] }

    /// i번째를 재생하고 앞뒤 미리 준비, 범위 밖은 바로 해제
    func focus(_ i: Int) {
        guard items.indices.contains(i) else { return }
        current = i
        clipProgress = 0
        // iPhone 18 Pro(12GB): 앞뒤 2칸씩 5개를 미리 준비해 빠르게 넘겨도 검은 화면이 없게
        for k in Array(slots.keys) where abs(k - i) > Self.window { release(k) }
        for k in (i - Self.window)...(i + Self.window) where items.indices.contains(k) && slots[k] == nil { prepare(k) }
        for (k, p) in slots where k != i { p.pause() }
        // 준비가 끝난 칸이면 지금 탐색하고, 아직이면 준비 관찰(itemReady)이 탐색·재생을 맡음
        if let p = slots[i], p.currentItem?.status == .readyToPlay { seekToStart(i) }
    }

    private func prepare(_ k: Int) {
        let c = items[k]
        let item = AVPlayerItem(url: c.fileURL)
        let p = AVPlayer(playerItem: item)
        p.isMuted = muted
        p.allowsExternalPlayback = false
        p.defaultRate = rate
        // automaticallyWaitsToMinimizeStalling은 기본값(true): false면 준비 전 play()가 씹혀 첫 장면에서 멈춤
        // 준비 전 탐색은 무시될 수 있어서 준비가 끝난 뒤에 구간 시작으로 이동
        readyObs[k] = item.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
            guard it.status == .readyToPlay else { return }
            let id = ObjectIdentifier(it)
            Task { @MainActor in self?.itemReady(k, id) }
        }
        observers[k] = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(k, CMTimeGetSeconds(t)) }
        }
        slots[k] = p
    }

    private func itemReady(_ k: Int, _ id: ObjectIdentifier) {
        guard let cur = slots[k]?.currentItem, ObjectIdentifier(cur) == id else { return }   // 그새 해제·교체됨
        seekToStart(k)
    }

    /// 구간 시작으로 탐색하고, 탐색이 끝난 뒤에 play() (탐색 중 play()가 씹히지 않게)
    private func seekToStart(_ k: Int) {
        guard let p = slots[k], items.indices.contains(k) else { return }
        let id = ObjectIdentifier(p)
        p.seek(to: CMTime(seconds: items[k].start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            // 연달아 탐색하면 앞의 것은 finished=false → 마지막 탐색 뒤에만 재생
            guard finished else { return }
            Task { @MainActor in self?.playIfCurrent(k, id) }
        }
    }

    /// 지금 칸이고 멈춤 상태가 아니면 재생 보장
    private func playIfCurrent(_ k: Int, _ id: ObjectIdentifier) {
        guard k == current, !paused, let p = slots[k], ObjectIdentifier(p) == id,
              p.timeControlStatus != .playing else { return }
        p.defaultRate = rate
        p.play()
    }

    private func tick(_ k: Int, _ t: Double) {
        guard k == current, items.indices.contains(k), slots[k] != nil else { return }
        let c = items[k]
        let span = max(0.5, c.end - c.start)
        let p = min(1, max(0, (t - c.start) / span))
        if abs(p - clipProgress) >= 0.01 { clipProgress = p }
        if t >= c.end {
            if loopClip {
                seekToStart(k)
            } else {
                onAdvance?()
            }
        }
    }

    private func release(_ k: Int) {
        guard let p = slots[k] else { return }
        if let o = observers.removeValue(forKey: k) { p.removeTimeObserver(o) }
        readyObs.removeValue(forKey: k)?.invalidate()
        p.pause()
        p.replaceCurrentItem(with: nil)
        slots[k] = nil
    }

    func togglePause() { paused ? resume() : pause() }

    func pause() { paused = true; slots[current]?.pause() }

    func resume() {
        paused = false
        guard let p = slots[current] else { return }
        p.defaultRate = rate
        // 아직 준비 전이면 준비 관찰이 탐색 뒤 재생함 (지금 play()하면 0초부터 돌다가 튐)
        if p.currentItem?.status == .readyToPlay { p.play() }
    }

    func tearDown() { for k in Array(slots.keys) { release(k) } }
}

/// 통합 오프라인 세로 스와이프 하이라이트 피드 (전체 클립 릴 / 히트맵 피크 / 현재 영상 클립 / 태그·별점 + 셔플↔순서 + 루프↔자동 다음)
struct HighlightShortsFeedView: View {
    typealias Filter = HighlightFeedBuilder.FeedFilter

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Query(sort: \VaultMediaItem.createdAt, order: .reverse) private var media: [VaultMediaItem]
    @Query private var clips: [MediaClip]
    @Query private var heatmaps: [MediaWatchHeatmap]
    @StateObject private var pool = ShortsPlayerPool()
    private let speaker = SpeakerGuard.shared
    private let videoFill = VideoFillSettings.shared
    @StateObject private var pacer: RhythmPacerEngine

    @State private var filter: Filter
    @State private var orderMode: HighlightFeedBuilder.OrderMode
    @State private var feed: [PlayableClip] = []
    @State private var position: Int?
    @State private var showUI = true
    @State private var showPacer: Bool
    @State private var showPacerSettings = false
    @State private var fullVideo: VaultMediaItem?
    @State private var coolLeft: Int?
    @State private var coolTotal = 25
    @State private var breathIn = true
    @State private var stops = 0
    @State private var startedAt = Date()
    @State private var blindRemainingSec = 0
    @State private var blindTask: Task<Void, Never>?
    @State private var coolTask: Task<Void, Never>?
    @State private var reported = false

    private let initialLoopClip: Bool
    let baseRate: Double
    let twistRule: ChallengeTwistRule
    /// 챌린지 목표 (분, 스톱 수) — 있으면 위에 진행 상황 표시
    let goal: (minutes: Int, stops: Int)?
    var onComplete: ((Bool) -> Void)?

    init(
        filter: Filter = .all,
        orderMode: HighlightFeedBuilder.OrderMode = .weightedShuffle,
        loopClip: Bool = true,
        pacerPreset: RhythmPreset? = nil,
        goal: (minutes: Int, stops: Int)? = nil,
        baseRate: Double = 1.0,
        twistRule: ChallengeTwistRule = .none,
        onComplete: ((Bool) -> Void)? = nil
    ) {
        _filter = State(initialValue: filter)
        _orderMode = State(initialValue: orderMode)
        _showPacer = State(initialValue: pacerPreset != nil)
        _pacer = StateObject(wrappedValue: RhythmPacerEngine(preset: pacerPreset ?? .waveInterval, durationMin: goal?.minutes ?? 10))
        self.initialLoopClip = loopClip
        self.goal = goal
        self.baseRate = baseRate
        self.twistRule = twistRule
        self.onComplete = onComplete
    }

    private var tags: [String] { Array(Set(media.flatMap(\.tags))).sorted() }
    private var currentMediaID: UUID? {
        if feed.indices.contains(pool.current) { return feed[pool.current].mediaID }
        if case .currentMedia(let id) = filter { return id }
        return nil
    }
    private var currentMediaFile: (id: UUID, url: URL)? {
        guard feed.indices.contains(pool.current) else { return nil }
        let c = feed[pool.current]
        return (c.mediaID, c.fileURL)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if feed.isEmpty {
                ContentUnavailableView("하이라이트가 없어요", systemImage: "rectangle.stack",
                                       description: Text(verbatim: "보관함 플레이어에서 A-B 구간을 저장하거나 영상을 몇 번 보면 많이 본 구간이 자동으로 들어와요."))
                    .foregroundStyle(.white)
            } else {
                pager
            }
            if showPacer { EdgePulseOverlayView(engine: pacer) }
            if showUI { overlay.transition(.opacity) }
            if pool.paused && coolLeft == nil && !(showPacer && pacer.inBreak) {
                VStack {
                    HStack {
                        Button { pool.resume() } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold))
                                Text(verbatim: "일시정지").font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .glassEffect(.regular, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.leading, 14)
                    .padding(.top, showUI ? 62 : 14)
                    Spacer()
                }
            }
            if showPacer && pacer.inBreak {
                VStack {
                    CooldownGuideCapsule(remaining: pacer.breakRemainingSec, total: 20, breathIn: pacer.breathIn)
                        .padding(.horizontal, 14)
                        .padding(.top, 58)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let c = coolLeft {
                VStack {
                    CooldownGuideCapsule(remaining: c, total: coolTotal, breathIn: breathIn) {
                        coolTask?.cancel()
                        coolTask = nil
                        coolLeft = nil
                        pool.resume()
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 58)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if !feed.isEmpty {
                VStack {
                    Spacer()
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.14))
                            Rectangle()
                                .fill(LinearGradient(colors: [AppTheme.neonViolet, AppTheme.neonCyan],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: g.size.width * pool.clipProgress)
                        }
                    }
                    .frame(height: 3)
                    .allowsHitTesting(false)
                }
                .ignoresSafeArea(edges: .bottom)
            }
            if blindRemainingSec > 0 && coolLeft == nil {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash.fill").foregroundStyle(AppTheme.neonAmber)
                        Text(verbatim: "1분 화면 가림 · 진동·오디오 집중 (\(blindRemainingSec)초)")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        Button("해제") { blindRemainingSec = 0; blindTask?.cancel() }
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(AppTheme.neonAmber)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .glassEffect(.regular.tint(AppTheme.neonAmber.opacity(0.25)), in: .capsule)
                    .padding(.bottom, 90)
                }
            }
            if phase != .active { PrivacyCover() }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!showUI)
        .animation(.easeInOut(duration: 0.2), value: showUI)
        .sheet(isPresented: $showPacerSettings) { PacerCustomizeSheet(engine: pacer, media: currentMediaFile) }
        .onAppear {
            // 섞이는 오디오 세션(잠금 화면에 안 뜸) + 스피커면 무음으로 시작 + 햅틱 엔진 복구
            MediaPrivacy.prepareVaultPlayback()
            pool.muted = speaker.startMuted
            pool.loopClip = initialLoopClip
            pool.baseRate = baseRate
            pacer.rateFactor = baseRate
            rebuild(); startedAt = Date(); pool.onAdvance = { advance() }
            if showPacer {
                _ = HapticCoachEngine.shared.ensureRunning()
                pacer.start()
            }
            if twistRule == .blindMinute { startBlindMinute() }
        }
        .onChange(of: speaker.headphones) { _, h in if speaker.enabled { pool.muted = !h } }
        .onDisappear {
            blindTask?.cancel()
            coolTask?.cancel()
            pool.tearDown()
            pacer.pause()
            TrainingCue.stop()
            if onComplete != nil && !reported { reported = true; onComplete?(false) }
        }
        .onChange(of: pacer.finished) { _, done in
            guard done, onComplete != nil, !reported else { return }
            if let g = goal, stops < g.stops { return }
            reported = true
            onComplete?(true)
        }
        .onChange(of: filter) { _, _ in rebuild() }
        .onChange(of: orderMode) { _, _ in rebuild() }
        .onChange(of: position) { _, p in
            if let p {
                pool.focus(p)
                markPlayed(p)
                if showPacer && pacer.running { _ = HapticCoachEngine.shared.ensureRunning() }
            }
        }
        .onChange(of: pacer.inBreak) { _, b in
            // 임계점 브레이크 정지 구간: 영상도 같이 멈추고 가림
            if b { pool.pause() } else if coolLeft == nil { pool.resume() }
        }
        .onChange(of: phase) { _, p in
            if p != .active {
                pool.pause()
                pacer.pause()
            }
        }
        .fullScreenCover(item: $fullVideo) { m in ABLoopPlayerView(mode: .single(m), context: ctx) }
    }

    private var pager: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(feed.indices, id: \.self) { i in
                    ZStack {
                        Color.black
                        if let p = pool.player(for: i) {
                            VideoSurface(player: p, fill: videoFill.fill, followPerson: videoFill.followPerson)
                        }
                    }
                    .containerRelativeFrame([.horizontal, .vertical])
                    .blur(radius: pacer.inBreak || coolLeft != nil || blindRemainingSec > 0 ? 30 : 0)
                    .id(i)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .onTapGesture { showUI.toggle() }
        .onLongPressGesture(minimumDuration: 2.0, maximumDistance: 30, perform: { pool.boost = true }, onPressingChanged: { if !$0 { pool.boost = false } })
        // 두 손가락 벌리기 = 9:16 채우기, 오므리기 = 전체 보기 (보관함 플레이어와 같은 설정)
        .simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.04).onEnded { v in _ = videoFill.pinch(v.magnification) })
    }

    private var overlay: some View {
        VStack {
            HStack(spacing: 8) {
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("닫기")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        chip("전체 클립 릴", .all)
                        chip("히트맵 피크", .heatmapPeaks)
                        if let cid = currentMediaID {
                            chip("현재 영상 클립", .currentMedia(cid))
                        }
                        chip("별점 4+", .topRated)
                        chip("최근 추가", .recent)
                        ForEach(tags, id: \.self) { chip($0, .tag($0)) }
                    }
                }
            }
            .padding(.horizontal, 12)
            if twistRule == .nonDominantHand {
                HStack {
                    StatusPill(text: "변주: 비주손 사용", color: AppTheme.neonAmber, icon: "hand.raised")
                    Spacer()
                }
                .padding(.horizontal, 14)
            }
            if let g = goal {
                TimelineView(.periodic(from: .now, by: 5)) { ctx in
                    let mins = Int(ctx.date.timeIntervalSince(startedAt) / 60)
                    HStack {
                        Text(verbatim: "목표 \(g.minutes)분 · 스톱 \(g.stops)회").font(.caption.weight(.semibold))
                        Spacer()
                        Text(verbatim: "\(mins)분 · 스톱 \(stops)회").font(.caption.monospacedDigit())
                        if mins >= g.minutes && stops >= g.stops {
                            Button("완료") {
                                reported = true
                                onComplete?(true)
                                dismiss()
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.horizontal, 12)
                }
            }
            Spacer()
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    if feed.indices.contains(pool.current) {
                        let c = feed[pool.current]
                        Text(verbatim: c.title).font(.headline).lineLimit(2)
                        Text(verbatim: c.isAuto ? "많이 본 구간" : "저장한 구간").font(.caption).opacity(0.7)
                    }
                    if showPacer {
                        PacerMiniControls(engine: pacer) { showPacerSettings = true }
                    }
                    HStack(spacing: 8) {
                        Button { pool.togglePause() } label: {
                            Image(systemName: pool.paused ? "play.fill" : "pause.fill")
                                .font(.system(size: 13, weight: .bold))
                                .frame(width: 34, height: 34)
                        }
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel(pool.paused ? "재생" : "일시정지")

                        Button {
                            orderMode = orderMode == .weightedShuffle ? .sequential : .weightedShuffle
                        } label: {
                            Label(orderMode.rawValue, systemImage: orderMode == .weightedShuffle ? "shuffle" : "list.number")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10).frame(height: 34)
                        }
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
                .foregroundStyle(.white)
                .shadow(radius: 4)
                Spacer()
                actionBar
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
    }

    /// 오른쪽 엄지 액션 바
    private var actionBar: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 10) {
                Menu {
                    ForEach((1...5).reversed(), id: \.self) { n in Button(String(repeating: "★", count: n)) { rate(n) } }
                } label: { side("star.fill", currentRating > 0 ? "\(currentRating)" : "별점") }
                Button { pool.loopClip.toggle() } label: {
                    side(pool.loopClip ? "repeat" : "arrow.down.to.line", pool.loopClip ? "루프" : "자동 다음")
                }
                Button {
                    showPacer.toggle()
                    if showPacer {
                        _ = HapticCoachEngine.shared.ensureRunning()
                        pacer.start()
                    } else {
                        pacer.pause()
                    }
                } label: { side("metronome", showPacer ? "HUD 끔" : "페이스") }
                Button { edgingStop() } label: { side("hand.raised.fill", "스톱", tint: .red) }
                Button { openFull() } label: { side("rectangle.expand.vertical", "원본") }
                Button { pool.muted.toggle() } label: { side(pool.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", pool.muted ? "음소거" : "소리") }
            }
        }
    }

    private func side(_ icon: String, _ label: String, tint: Color? = nil) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold))
            Text(verbatim: label).font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(.white)
        .frame(width: 54, height: 54)
        .glassEffect(tint.map { Glass.regular.tint($0.opacity(0.55)).interactive() } ?? Glass.regular.interactive(), in: .circle)
    }

    private func chip(_ title: String, _ f: Filter) -> some View {
        Button { filter = f } label: {
            Text(verbatim: title).font(.caption.weight(filter == f ? .bold : .regular))
                .padding(.horizontal, 12).frame(height: 32)
        }
        .glassEffect(filter == f ? Glass.regular.tint(.white.opacity(0.3)).interactive() : Glass.regular.interactive(), in: .capsule)
        .foregroundStyle(.white)
    }

    private var currentRating: Int { feed.indices.contains(pool.current) ? feed[pool.current].rating : 0 }

    private func rebuild() {
        let all = HighlightSource.build(items: media, clips: clips, heatmaps: heatmaps)
        let meta = Dictionary(media.map {
            ($0.id, HighlightFeedBuilder.MediaMeta(tags: $0.tags, createdAt: $0.createdAt, lastPlayedAt: $0.lastPlayedAt))
        }, uniquingKeysWith: { a, _ in a })
        feed = HighlightFeedBuilder.build(clips: all, mediaByID: meta, filter: filter, order: orderMode)
        pool.setItems(feed)
        position = feed.isEmpty ? nil : 0
    }

    private func advance() {
        let next = pool.current + 1
        if feed.indices.contains(next) { withAnimation { position = next } }
        else if !feed.isEmpty { withAnimation { position = 0 } }
    }

    private func markPlayed(_ i: Int) {
        guard feed.indices.contains(i), !feed[i].isAuto else { return }
        let id = feed[i].id
        if let c = try? ctx.fetch(FetchDescriptor<MediaClip>(predicate: #Predicate { $0.id == id })).first {
            c.lastPlayedAt = Date()
            c.playCount += 1
            try? ctx.save()
        }
    }

    private func rate(_ n: Int) {
        guard feed.indices.contains(pool.current) else { return }
        let c = feed[pool.current]
        feed[pool.current].rating = n
        if c.isAuto {
            media.first(where: { $0.id == c.mediaID })?.rating = n
        } else {
            let id = c.id
            (try? ctx.fetch(FetchDescriptor<MediaClip>(predicate: #Predicate { $0.id == id })))?.first?.rating = n
        }
        try? ctx.save()
    }

    private func openFull() {
        guard feed.indices.contains(pool.current) else { return }
        pool.pause()
        fullVideo = media.first { $0.id == feed[pool.current].mediaID }
    }

    private func startBlindMinute() {
        blindTask?.cancel()
        blindRemainingSec = 60
        blindTask = Task { @MainActor in
            while blindRemainingSec > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                blindRemainingSec -= 1
            }
        }
    }

    /// 엣징 스톱: 영상 멈춤 + 가림 + 역케겔 호흡 후 자동 재개
    private func edgingStop() {
        guard coolLeft == nil else {
            coolTask?.cancel()
            coolTask = nil
            coolLeft = nil
            pool.resume()
            return
        }
        stops += 1
        pool.pause()
        let baseTotal = (try? ctx.fetch(FetchDescriptor<TrainerSettings>()))?.first?.cooldownSec ?? 25
        let total = twistRule == .reverseKegel30s ? max(30, baseTotal) : baseTotal
        coolTotal = total
        coolLeft = total
        breathIn = true
        _ = HapticCoachEngine.shared.ensureRunning()
        TrainingCue.breath(4, inhale: true)
        coolTask?.cancel()
        coolTask = Task { @MainActor in
            var left = total
            while left > 0, !Task.isCancelled, coolLeft != nil {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, coolLeft != nil else { return }
                left -= 1
                coolLeft = left
                if (total - left) % 4 == 0 { breathIn.toggle(); TrainingCue.breath(4, inhale: breathIn) }
            }
            if !Task.isCancelled, coolLeft != nil {
                coolLeft = nil
                pool.resume()
            }
        }
    }
}
