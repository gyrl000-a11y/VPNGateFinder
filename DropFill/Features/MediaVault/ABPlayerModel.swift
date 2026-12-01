import AVFoundation
import Observation
import SwiftData
import SwiftUI
import UIKit

/// 재생할 구간 하나 (하이라이트 릴·쇼츠 피드에서 씀)
struct PlayableClip: Identifiable, Equatable {
    var id: UUID
    var mediaID: UUID
    var fileURL: URL
    var title: String
    var start: Double
    var end: Double
    var rating: Int
    var lastPlayedAt: Date?
    /// 저장된 MediaClip이 아니라 히트맵 피크에서 만든 구간
    var isAuto = false
}

/// A-B 반복 플레이어. 한 영상 모드와 하이라이트 릴(여러 영상의 구간 연속 재생) 모드가 있다.
/// @Observable: 시간 막대처럼 currentTime을 읽는 부분만 다시 그림. ObservableObject는 @StateObject용
@MainActor
@Observable
final class ABPlayerModel: ObservableObject {
    enum Mode { case single(VaultMediaItem), reel([PlayableClip]) }

    let player = AVPlayer()
    let mode: Mode
    private let ctx: ModelContext

    /// 화면용 재생 위치 (0.1초 단위로만 갱신)
    private(set) var currentTime = 0.0
    /// 실제 재생 위치 (매 틱 갱신, 화면 갱신 안 함)
    @ObservationIgnored private var exactTime = 0.0
    private(set) var duration = 0.0
    private(set) var isPlaying = false
    private(set) var title = ""
    var loop: ClosedRange<Double>?
    var aMark: Double?
    private(set) var buckets: [Int] = []
    private(set) var clips: [MediaClip] = []
    var boost = false { didSet { applyRate() } }
    var volume: Float = 1 { didSet { player.volume = volume } }
    /// 스피커 무음 안전장치·음소거 버튼
    var muted = false { didSet { player.isMuted = muted } }
    var toast: String?

    /// 엣징 스톱: 남은 초 (nil이면 진행 중 아님)
    private(set) var breathingLeft: Int?
    private(set) var breathIn = true
    @ObservationIgnored var cooldownSec = 25

    @ObservationIgnored private(set) var mediaID: UUID?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var lastBucket = -1
    @ObservationIgnored private var heatmap: MediaWatchHeatmap?
    @ObservationIgnored private var unsavedTicks = 0
    @ObservationIgnored private var peakIndex = 0
    @ObservationIgnored private var reelRecent: [UUID] = []
    @ObservationIgnored private(set) var currentClip: PlayableClip?
    @ObservationIgnored private var breathTask: Task<Void, Never>?

    init(mode: Mode, context: ModelContext) {
        self.mode = mode
        ctx = context
        player.preventsDisplaySleepDuringVideoPlayback = true
        // 섞이는 오디오 세션 → 잠금 화면 '지금 재생 중'에 안 뜸. 스피커면 무음으로 시작
        player.allowsExternalPlayback = false
        MediaPrivacy.prepareVaultPlayback()
        muted = SpeakerGuard.shared.startMuted
        player.isMuted = muted
        player.automaticallyWaitsToMinimizeStalling = false   // 기기 안 파일: 버퍼링 대기 없이 바로 재생
        if let t = (try? context.fetch(FetchDescriptor<TrainerSettings>()))?.first {
            cooldownSec = t.cooldownSec
            TrainingCue.apply(t)
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
                                                  queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(CMTimeGetSeconds(t)) }
        }
        switch mode {
        case .single(let item):
            open(item.fileURL, mediaID: item.id, title: item.title)
            item.lastPlayedAt = Date()
            try? ctx.save()
        case .reel:
            nextInReel()
        }
    }

    func stop() {
        player.pause()
        saveHeatmap()
        breathTask?.cancel()
        if let o = observer { player.removeTimeObserver(o); observer = nil }
    }

    // MARK: 열기

    @ObservationIgnored private var currentURL: URL?

    private func open(_ url: URL, mediaID id: UUID, title t: String, at start: Double = 0) {
        saveHeatmap()
        mediaID = id
        currentURL = url
        title = t
        lastBucket = -1
        peakIndex = 0
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        loadHeatmap(id)
        loadClips(id)
        Task {
            let d = (try? await item.asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            self.duration = d.isFinite ? d : 0
        }
        if start > 0 { seek(start, record: false) }
        play()
    }

    private func loadHeatmap(_ id: UUID) {
        let d = FetchDescriptor<MediaWatchHeatmap>(predicate: #Predicate { $0.mediaID == id })
        heatmap = (try? ctx.fetch(d))?.first
        if heatmap == nil {
            let h = MediaWatchHeatmap(mediaID: id)
            ctx.insert(h)
            heatmap = h
        }
        buckets = heatmap?.buckets ?? []
    }

    func loadClips(_ id: UUID) {
        let d = FetchDescriptor<MediaClip>(predicate: #Predicate { $0.mediaID == id },
                                           sortBy: [SortDescriptor(\.startSec)])
        clips = (try? ctx.fetch(d)) ?? []
    }

    private func saveHeatmap() {
        guard let h = heatmap, h.buckets != buckets else { return }
        h.buckets = buckets
        h.updatedAt = Date()
        try? ctx.save()
    }

    // MARK: 재생

    func play() { player.play(); applyRate(); isPlaying = true }
    func pause() { player.pause(); isPlaying = false }
    func toggle() { isPlaying ? pause() : play() }

    /// 길게 눌렀을 때 배속 (2배는 너무 빨라서 1.5배)
    static let boostRate: Double = 1.5

    private func applyRate() {
        guard isPlaying || player.rate > 0 else { return }
        player.rate = boost ? Float(Self.boostRate) : 1.0
    }

    /// 지금 재생 중인 영상 파일과 id (페이스 메이커 음악 BPM 분석용)
    var currentMediaFile: (id: UUID, url: URL)? {
        guard let id = mediaID, let url = currentURL else { return nil }
        return (id, url)
    }

    /// 화면 갱신 없이 읽는 정확한 재생 위치
    var exactPlaybackTime: Double { exactTime }

    func skip(_ delta: Double) { seek(exactTime + delta) }

    func seek(_ t: Double, record: Bool = true) {
        let target = max(0, duration > 0 ? min(t, duration - 0.1) : t)
        if record { HeatmapMath.record(HeatmapMath.bucket(for: target), into: &buckets) }  // 반복 탐색도 누적
        lastBucket = HeatmapMath.bucket(for: target)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        exactTime = target
        currentTime = target
    }

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        exactTime = t
        if abs(t - currentTime) >= 0.1 { currentTime = t }
        let playing = player.rate > 0
        if playing != isPlaying { isPlaying = playing }
        if isPlaying {
            let b = HeatmapMath.bucket(for: t)
            if b != lastBucket {
                HeatmapMath.record(b, into: &buckets)
                lastBucket = b
                unsavedTicks += 1
                if unsavedTicks >= 6 { unsavedTicks = 0; saveHeatmap() }
            }
        }
        // 구간 끝에 닿으면 끊김 없이 처음으로 (릴 모드는 다음 클립)
        if let r = loop, t >= r.upperBound {
            if case .reel = mode { nextInReel() } else { seek(r.lowerBound, record: false) }
        } else if duration > 0, t >= duration - 0.15, case .single = mode, loop == nil {
            pause()
        }
    }

    // MARK: A-B 구간

    /// 첫 번째 누름 = A, 두 번째 = B (구간 저장 + 반복 시작)
    func markAB() {
        guard let id = mediaID else { return }
        if let a = aMark {
            let b = exactTime
            aMark = nil
            guard abs(b - a) >= 1 else { flash("구간이 너무 짧아요"); return }
            let (s, e) = a < b ? (a, b) : (b, a)
            let clip = MediaClip(mediaID: id, label: "구간 \(clips.count + 1)", startSec: s, endSec: e)
            ctx.insert(clip)
            try? ctx.save()
            loadClips(id)
            loop = s...e
            flash("구간 저장 · 반복 재생")
        } else {
            aMark = exactTime
            flash("A 지점 · 다시 누르면 B")
        }
    }

    func toggleLoop() {
        if loop != nil { loop = nil; flash("반복 끔"); return }
        if let c = clipAround(exactTime) ?? clips.first { playClip(c) } else { flash("저장된 구간이 없어요") }
    }

    func playClip(_ c: MediaClip) {
        loop = c.startSec...c.endSec
        c.lastPlayedAt = Date()
        c.playCount += 1
        try? ctx.save()
        seek(c.startSec, record: false)
        play()
    }

    private func clipAround(_ t: Double) -> MediaClip? { clips.first { $0.startSec <= t && t <= $0.endSec } }

    func adjacentClip(_ dir: Int) {
        if case .reel = mode {
            if dir > 0 { nextInReel() } else { flash("릴은 다음으로만 넘어가요") }
            return
        }
        guard !clips.isEmpty else { flash("저장된 구간이 없어요"); return }
        let cur = loop?.lowerBound ?? exactTime
        let target: MediaClip?
        if dir > 0 {
            target = clips.first(where: { $0.startSec > cur + 0.5 }) ?? clips.first
        } else {
            target = clips.last(where: { $0.startSec < cur - 0.5 }) ?? clips.last
        }
        if let c = target { playClip(c) }
    }

    func deleteClip(_ c: MediaClip) {
        if loop == c.startSec...c.endSec { loop = nil }
        ctx.delete(c)
        try? ctx.save()
        if let id = mediaID { loadClips(id) }
    }

    /// 많이 본 상위 3곳을 차례로 이동 (A·B를 안 찍어도 됨)
    func jumpToPeak() {
        let p = HeatmapMath.peaks(buckets)
        guard !p.isEmpty else { flash("아직 시청 기록이 부족해요"); return }
        let b = p[peakIndex % p.count]
        peakIndex += 1
        seek(HeatmapMath.seconds(of: b), record: false)
        play()
        flash("많이 본 구간 \((peakIndex - 1) % p.count + 1)/\(p.count)")
    }

    // MARK: 하이라이트 릴

    func nextInReel() {
        guard case .reel(let all) = mode else { return }
        let cands = all.map { WeightedHighlightShuffler.Candidate(id: $0.id, rating: $0.rating, lastPlayedAt: $0.lastPlayedAt) }
        guard let pick = WeightedHighlightShuffler.next(from: cands, recent: reelRecent),
              let c = all.first(where: { $0.id == pick.id }) else { flash("재생할 구간이 없어요"); return }
        reelRecent.append(c.id)
        currentClip = c
        if !c.isAuto {
            let cid = c.id
            if let m = try? ctx.fetch(FetchDescriptor<MediaClip>(predicate: #Predicate { $0.id == cid })).first {
                m.lastPlayedAt = Date()
                m.playCount += 1
                try? ctx.save()
            }
        }
        loop = c.start...c.end
        if mediaID == c.mediaID {
            seek(c.start, record: false)
            play()
        } else {
            open(c.fileURL, mediaID: c.mediaID, title: c.title, at: c.start)
        }
    }

    // MARK: 엣징 스톱 (일시정지 + 화면 가림 + 호흡 안내 후 자동 재개)

    func edgingStop() {
        if breathingLeft != nil { endBreathing(); return }
        pause()
        breathingLeft = cooldownSec
        breathIn = true
        breathTask = Task { [weak self] in
            var left = self?.cooldownSec ?? 25
            var phaseSec = 0
            while left > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                left -= 1
                phaseSec += 1
                await MainActor.run {
                    guard let self else { return }
                    self.breathingLeft = left
                    if phaseSec % 4 == 0 {
                        self.breathIn.toggle()
                        BreathCue.shared.cue(inhale: self.breathIn)
                    }
                }
            }
            await MainActor.run { self?.endBreathing() }
        }
        BreathCue.shared.cue(inhale: true)
    }

    func endBreathing() {
        breathTask?.cancel()
        breathTask = nil
        guard breathingLeft != nil else { return }
        breathingLeft = nil
        play()
    }

    func flash(_ t: String) {
        toast = t
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            if self.toast == t { self.toast = nil }
        }
    }
}

/// 엣징 스톱 호흡 신호: 트레이너의 햅틱 + 이어폰 저음 톤
@MainActor
final class BreathCue {
    static let shared = BreathCue()
    func cue(inhale: Bool) { TrainingCue.breath(4, inhale: inhale) }
}
