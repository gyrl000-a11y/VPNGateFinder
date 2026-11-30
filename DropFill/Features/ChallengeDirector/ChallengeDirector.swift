import SwiftData
import SwiftUI

/// 오늘의 미션 한 장
struct SoloChallenge: Equatable {
    enum Category: String, CaseIterable {
        case highlightMix, rhythmControl, sensoryReset
        var title: String {
            switch self {
            case .highlightMix: return "큐레이션 믹스"
            case .rhythmControl: return "리듬 완주"
            case .sensoryReset: return "감각 리셋"
            }
        }
        var symbol: String {
            switch self {
            case .highlightMix: return "rectangle.stack"
            case .rhythmControl: return "metronome"
            case .sensoryReset: return "waveform.path.ecg"
            }
        }
    }

    var category: Category
    var title: String
    var minutes: Int
    var stops: Int
    var preset: RhythmPreset?
    var tag: String?
    var minRating: Int
}

/// 리듬 미션에서 같이 틀 영상
enum ChallengeMedia: String, CaseIterable, Hashable {
    case shuffle, random, highlight, feed, off
    var title: String {
        switch self {
        case .shuffle: return "무작위"
        case .random: return "랜덤 영상"
        case .highlight: return "하이라이트 릴"
        case .feed: return "세로 피드"
        case .off: return "영상 없이"
        }
    }
    var caption: String {
        switch self {
        case .shuffle: return "미션을 뽑을 때마다 랜덤 영상·하이라이트 릴·세로 피드 중 하나를 골라요."
        case .random: return "보관함 영상 하나를 무작위로 틀고 페이스 메이커 빛을 겹쳐요."
        case .highlight: return "저장한 구간과 많이 본 구간만 이어서 틀어요. 없으면 랜덤 영상으로 바뀌어요."
        case .feed: return "세로로 넘기는 하이라이트 피드에서 미션을 해요."
        case .off: return "영상 없이 진동·이어폰 페이스 메이커만으로 해요."
        }
    }
}

/// 로컬 데이터(태그·별점·컨디션 상태)만으로 규칙 기반 미션을 만든다
enum SoloChallengeDirector {
    struct Context {
        /// 태그 → 그 태그 영상을 마지막으로 본 때 (안 봤으면 nil)
        var tagLastWatched: [String: Date?] = [:]
        var clipCount = 0
        var state: LibidoState = .freeWindow
    }

    static func make(_ c: Context, now: Date = Date(), random: () -> Double = { Double.random(in: 0..<1) }) -> SoloChallenge {
        func pick<T>(_ a: [T]) -> T { a[min(a.count - 1, Int(random() * Double(a.count)))] }

        // 비축·감도 리셋 중이면 영상 없는 감각 리셋을 먼저 권함
        var cats: [SoloChallenge.Category] = c.clipCount > 0 ? [.highlightMix, .rhythmControl, .sensoryReset] : [.rhythmControl, .sensoryReset]
        if c.state == .energySave || c.state == .sensitivityReset {
            cats = [.sensoryReset, .sensoryReset, .sensoryReset] + cats
        }
        let cat = pick(cats)

        switch cat {
        case .highlightMix:
            // 최근 7일 안에 덜 본 태그 우선
            let weekAgo = now.addingTimeInterval(-7 * 86_400)
            let stale = c.tagLastWatched.filter { ($0.value ?? .distantPast) < weekAgo }.map(\.key).sorted()
            let tag = stale.isEmpty ? (c.tagLastWatched.keys.sorted().isEmpty ? nil : pick(c.tagLastWatched.keys.sorted())) : pick(stale)
            let minRating = pick([0, 3, 4])
            let stops = pick([2, 3, 4])
            let minutes = pick([6, 8, 10, 12])
            let days = tag.flatMap { c.tagLastWatched[$0] ?? nil }.map { Int(now.timeIntervalSince($0) / 86_400) }
            var parts: [String] = []
            if let t = tag { parts.append(days.map { "\($0)일 안 본 ‘\(t)’" } ?? "‘\(t)’") }
            if minRating > 0 { parts.append("별점 \(minRating)+") }
            let head = (parts.isEmpty ? "전체" : parts.joined(separator: " ")) + " 클립 피드"
            return SoloChallenge(category: cat, title: "\(head) · 스톱-이완 \(stops)회 통과 · \(minutes)분",
                                 minutes: minutes, stops: stops, preset: pick([nil, .waveInterval]), tag: tag, minRating: minRating)
        case .rhythmControl:
            let p = pick(RhythmPreset.allCases)
            let minutes = pick([6, 8, 10, 12])
            let extra = p == .edgingBreak ? " · 브레이크 \(max(1, minutes * 60 / 80))회" : ""
            return SoloChallenge(category: cat, title: "\(p.title) 페이스 메이커 \(minutes)분 완주\(extra)",
                                 minutes: minutes, stops: 0, preset: p, tag: nil, minRating: 0)
        case .sensoryReset:
            let minutes = pick([6, 8, 10])
            let p = pick([RhythmPreset.waveInterval, .edgingBreak])
            return SoloChallenge(category: cat, title: "영상 OFF · 진동/이어폰 페이스 메이커만으로 \(minutes)분 비사정 엣징",
                                 minutes: minutes, stops: 0, preset: p, tag: nil, minRating: 0)
        }
    }

    /// 오늘(또는 어제)까지 이어진 완료 연속 일수
    static func streak(_ completedDays: [Date], now: Date = Date()) -> Int {
        let cal = Calendar.current
        let days = Set(completedDays.map { cal.startOfDay(for: $0) })
        var d = cal.startOfDay(for: now)
        if !days.contains(d) { d = cal.date(byAdding: .day, value: -1, to: d) ?? d }
        var n = 0
        while days.contains(d) {
            n += 1
            d = cal.date(byAdding: .day, value: -1, to: d) ?? d
        }
        return n
    }
}

/// 오늘의 랜덤 챌린지 카드
struct ChallengeCardView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \VaultMediaItem.createdAt) private var media: [VaultMediaItem]
    @Query private var clips: [MediaClip]
    @Query(sort: \ChallengeSessionLog.date, order: .reverse) private var logs: [ChallengeSessionLog]
    @State private var challenge: SoloChallenge?
    @State private var running: SoloChallenge?
    @State private var currentLog: ChallengeSessionLog?
    @Query private var heatmaps: [MediaWatchHeatmap]
    /// 영상 OFF가 아닌 미션에서 보관함 영상을 같이 틀지
    @AppStorage("challenge.media") private var mediaRaw = ChallengeMedia.shuffle.rawValue
    @State private var rolledMedia: ChallengeMedia = .random

    private var completedDays: [Date] { logs.filter(\.completed).map(\.date) }
    private var mediaChoice: ChallengeMedia { ChallengeMedia(rawValue: mediaRaw) ?? .shuffle }
    /// 영상 OFF(감각 리셋)가 아니고 보관함에 영상이 있으면 영상 옵션을 보여 줌
    private var videoAllowed: Bool { challenge.map { $0.category == .rhythmControl } == true && !media.isEmpty }
    private var effectiveMedia: ChallengeMedia { mediaChoice == .shuffle ? rolledMedia : mediaChoice }

    var body: some View {
        OLEDScroll {
            if let c = challenge {
                BentoCard(accent: AppTheme.neonViolet) {
                    StatusPill(text: c.category.title, color: AppTheme.neonViolet, icon: c.category.symbol)
                    Text(verbatim: c.title).font(.system(size: 20, weight: .bold)).foregroundStyle(AppTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let p = c.preset {
                        MicroCaption("페이스 메이커: \(p.title) — \(p.detail)")
                    }
                    if videoAllowed {
                        StatusPill(text: "영상: " + effectiveMedia.title, color: AppTheme.neonAmber, icon: "play.rectangle")
                    }
                }
            }

            if videoAllowed {
                BentoCard {
                    SectionHeaderRow("영상과 함께")
                    ChipPicker(options: ChallengeMedia.allCases, selection: Binding(get: { mediaChoice }, set: { mediaRaw = $0.rawValue; reroll() }),
                               title: { $0.title }, color: AppTheme.neonAmber)
                    MicroCaption(mediaChoice.caption)
                }
            }

            BentoCard {
                HStack {
                    MetricRing(progress: min(1, Double(SoloChallengeDirector.streak(completedDays)) / 7),
                               value: "\(SoloChallengeDirector.streak(completedDays))일", label: "연속 달성",
                               color: AppTheme.neonViolet, size: 104)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(SoloChallenge.Category.allCases, id: \.self) { cat in
                            ValueRow(title: cat.title, value: "\(logs.filter { $0.completed && $0.category == cat.rawValue }.count)회")
                        }
                    }
                }
                MicroCaption("매일 한 번 미션을 끝내면 연속 기록이 이어져요. 7일이 한 바퀴예요.")
            }

            if !logs.isEmpty {
                BentoCard {
                    SectionHeaderRow("최근")
                    ForEach(logs.prefix(8)) { l in
                        HStack {
                            Image(systemName: l.completed ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(l.completed ? AppTheme.neonGreen : AppTheme.textTertiary)
                            Text(verbatim: l.title).font(.system(size: 14)).foregroundStyle(AppTheme.textPrimary).lineLimit(2)
                        }
                    }
                }
            }
        }
        .navigationTitle("오늘의 챌린지")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            HStack(spacing: 10) {
                PrimaryActionButton(title: "다시 뽑기", icon: "dice", color: AppTheme.textPrimary, filled: false) { reroll() }
                PrimaryActionButton(title: "지금 시작", icon: "play.fill", color: AppTheme.neonViolet) { start() }
                    .disabled(challenge == nil)
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
        .fullScreenCover(item: Binding(get: { running.map(RunningChallenge.init) }, set: { if $0 == nil { running = nil } })) { r in
            runner(r.challenge)
        }
        .onAppear { if challenge == nil { reroll() } }
    }

    struct RunningChallenge: Identifiable {
        let challenge: SoloChallenge
        var id: String { challenge.title }
    }

    @ViewBuilder
    private func runner(_ c: SoloChallenge) -> some View {
        switch c.category {
        case .highlightMix:
            HighlightShortsFeedView(filter: c.tag.map { HighlightShortsFeedView.Filter.tag($0) }
                                        ?? (c.minRating >= 4 ? HighlightShortsFeedView.Filter.topRated : .all),
                                    pacerPreset: c.preset, goal: (c.minutes, c.stops)) { done in finish(done) }
        case .rhythmControl where videoAllowed && effectiveMedia != .off:
            videoRunner(c)
        case .rhythmControl, .sensoryReset:
            RhythmPacerStandaloneView(preset: c.preset ?? .waveInterval, minutes: c.minutes) { done in finish(done) }
        }
    }

    /// 리듬 미션 + 보관함 영상 (랜덤 영상 / 하이라이트 릴 / 세로 피드)
    @ViewBuilder
    private func videoRunner(_ c: SoloChallenge) -> some View {
        let highlights = HighlightSource.build(items: media, clips: clips, heatmaps: heatmaps)
        switch effectiveMedia {
        case .feed where !highlights.isEmpty:
            HighlightShortsFeedView(filter: .all, pacerPreset: c.preset ?? .waveInterval, goal: (c.minutes, 0)) { done in finish(done) }
        case .highlight where !highlights.isEmpty:
            ABLoopPlayerView(mode: .reel(HighlightSource.weightedOrder(highlights)), context: ctx,
                             pacerPreset: c.preset ?? .waveInterval, pacerMinutes: c.minutes) { done in finish(done) }
        default:
            if let item = media.randomElement() {
                ABLoopPlayerView(mode: .single(item), context: ctx,
                                 pacerPreset: c.preset ?? .waveInterval, pacerMinutes: c.minutes) { done in finish(done) }
            }
        }
    }

    private func reroll() {
        // '무작위'면 미션마다 영상 방식도 섞음 (하이라이트가 없으면 랜덤 영상)
        let hasHighlights = !clips.isEmpty || heatmaps.contains { $0.buckets.contains { $0 > 0 } }
        rolledMedia = (hasHighlights ? [.random, .highlight, .feed] : [ChallengeMedia.random]).randomElement() ?? .random
        var tagLast: [String: Date?] = [:]
        for m in media {
            for t in m.tags {
                let prev = tagLast[t] ?? nil
                tagLast[t] = [prev, m.lastPlayedAt].compactMap { $0 }.max()
            }
        }
        let state = LibidoStateEngine.evaluate(LibidoQuickLog.input(context: ctx).0).state
        challenge = SoloChallengeDirector.make(.init(tagLastWatched: tagLast, clipCount: clips.count, state: state))
    }

    private func start() {
        guard let c = challenge else { return }
        let log = ChallengeSessionLog(category: c.category.rawValue, title: c.title, targetMinutes: c.minutes)
        ctx.insert(log)
        try? ctx.save()
        currentLog = log
        running = c
    }

    private func finish(_ done: Bool) {
        currentLog?.completed = done
        try? ctx.save()
        if done {
            reroll()
        }
    }
}
