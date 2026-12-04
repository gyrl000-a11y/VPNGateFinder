import SwiftData
import SwiftUI

/// 상단 목표 필터: 전체 / 비사정 전용 / 마무리 포함
enum ChallengeGoalFilter: String, CaseIterable, Identifiable, Hashable {
    case all = "전체"
    case nonReleaseOnly = "비사정 전용"
    case withRelease = "마무리 포함"
    var id: String { rawValue }
}

/// 챌린지 마무리 목표 (영상 ON에서도 비사정 엣징 허용)
enum ChallengeFinishGoal: String, CaseIterable, Hashable {
    case nonRelease = "비사정 엣징"
    case releaseAllowed = "마무리 허용"
}

/// 랜덤 영상 소스
enum ChallengeVideoSource: String, CaseIterable, Hashable {
    case randomTag = "랜덤 태그 1개"
    case staleClips = "오래 안 본 클립"
    case topRated = "별점 4+"
    case heatmapPeaks = "히트맵 피크 전용"
    case videoOff = "영상 OFF"
}

/// 변주 룰
enum ChallengeTwistRule: String, CaseIterable, Hashable {
    case none = "기본 진행"
    case reverseKegel30s = "스톱 시 역케겔 30초"
    case blindMinute = "1분 화면 가리고 진동·오디오만"
    case nonDominantHand = "비주손 사용"

    var detail: String {
        switch self {
        case .none: return "별도 제약 없이 리듬과 스톱 규칙만 따라요."
        case .reverseKegel30s: return "멈출 때마다 30초 동안 역케겔·복식호흡으로 완전히 풀어요."
        case .blindMinute: return "첫 1분은 화면을 가리고 진동·오디오 박자에만 집중해요."
        case .nonDominantHand: return "익숙하지 않은 손으로 진행해 감각과 템포 조절력을 높여요."
        }
    }
}

/// 항목별 잠금 슬롯
enum ChallengeLockSlot: String, CaseIterable, Hashable {
    case goal, videoSource, preset, stops, playbackRate, twistRule, minutes
}

/// 잠긴 항목 집합
struct ChallengeLocks: Equatable {
    var locked: Set<ChallengeLockSlot> = []
    func isLocked(_ slot: ChallengeLockSlot) -> Bool { locked.contains(slot) }
    mutating func toggle(_ slot: ChallengeLockSlot) {
        if locked.contains(slot) { locked.remove(slot) } else { locked.insert(slot) }
    }
}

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
    var finishGoal: ChallengeFinishGoal = .nonRelease
    var videoSource: ChallengeVideoSource = .staleClips
    var playbackRate: Double = 1.0
    var twistRule: ChallengeTwistRule = .none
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
    /// 결과 기록 규칙: 한 번 완주로 기록되면 뒤에 오는 결과(화면이 닫히며 오는 '실패' 등)로 덮어쓰지 않음
    static func acceptsResult(alreadyCompleted: Bool) -> Bool { !alreadyCompleted }

    struct Context {
        /// 태그 → 그 태그 영상을 마지막으로 본 때 (안 봤으면 nil)
        var tagLastWatched: [String: Date?] = [:]
        var clipCount = 0
        var state: LibidoState = .freeWindow
        var goalFilter: ChallengeGoalFilter = .all
        var hasHeatmapPeaks: Bool = false
    }

    static func make(_ c: Context, now: Date = Date(), previous: SoloChallenge? = nil,
                     locks: ChallengeLocks = .init(),
                     random: () -> Double = { Double.random(in: 0..<1) }) -> SoloChallenge {
        func pick<T>(_ a: [T]) -> T {
            let r = min(0.999999, max(0.0, random()))
            return a[min(a.count - 1, Int(r * Double(a.count)))]
        }

        // 카테고리 후보 구성
        var cats: [SoloChallenge.Category]
        switch c.goalFilter {
        case .all:
            cats = c.clipCount > 0 ? [.highlightMix, .rhythmControl, .sensoryReset] : [.rhythmControl, .sensoryReset]
            if c.state == .energySave || c.state == .sensitivityReset {
                cats = [.sensoryReset, .sensoryReset, .sensoryReset] + cats
            }
        case .nonReleaseOnly:
            // 비사정 전용에서도 영상 ON(.highlightMix, .rhythmControl) 허용
            cats = c.clipCount > 0 ? [.highlightMix, .rhythmControl, .sensoryReset] : [.rhythmControl, .sensoryReset]
        case .withRelease:
            cats = c.clipCount > 0 ? [.highlightMix, .rhythmControl] : [.rhythmControl]
        }

        // 잠긴 영상 소스가 videoOff면 sensoryReset, 영상 소스면 영상 ON 카테고리 유지
        let cat: SoloChallenge.Category
        if let prev = previous, locks.isLocked(.videoSource) {
            if prev.videoSource == .videoOff {
                cat = .sensoryReset
            } else {
                cat = prev.category == .sensoryReset ? (c.clipCount > 0 ? .highlightMix : .rhythmControl) : prev.category
            }
        } else {
            cat = pick(cats)
        }

        // 목표(비사정 엣징 / 마무리 허용) — 상단 필터가 지정되면 잠금보다 우선
        let finishGoal: ChallengeFinishGoal
        switch c.goalFilter {
        case .nonReleaseOnly:
            finishGoal = .nonRelease
        case .withRelease:
            finishGoal = .releaseAllowed
        case .all:
            if let prev = previous, locks.isLocked(.goal) {
                finishGoal = prev.finishGoal
            } else if cat == .sensoryReset || c.state == .energySave || c.state == .sensitivityReset {
                finishGoal = .nonRelease
            } else {
                finishGoal = pick([.nonRelease, .nonRelease, .releaseAllowed])
            }
        }

        // 페이스메이커 커브 (4종)
        let preset: RhythmPreset?
        if let prev = previous, locks.isLocked(.preset) {
            preset = prev.preset ?? pick(RhythmPreset.allCases)
        } else {
            preset = cat == .sensoryReset ? pick([RhythmPreset.waveInterval, .edgingBreak, .randomSurprise]) : pick(RhythmPreset.allCases)
        }

        // 랜덤 스톱 (3~6회)
        let stops: Int
        if let prev = previous, locks.isLocked(.stops) {
            stops = prev.stops
        } else {
            stops = pick([3, 4, 5, 6])
        }

        // 구간 배속 (0.75x / 1.0x / 1.25x)
        let playbackRate: Double
        if let prev = previous, locks.isLocked(.playbackRate) {
            playbackRate = prev.playbackRate
        } else {
            playbackRate = cat == .sensoryReset ? 1.0 : pick([0.75, 1.0, 1.25])
        }

        // 변주 룰
        let twistRule: ChallengeTwistRule
        if let prev = previous, locks.isLocked(.twistRule) {
            twistRule = prev.twistRule
        } else {
            let twistPool: [ChallengeTwistRule] = cat == .sensoryReset
                ? [.none, .reverseKegel30s, .nonDominantHand]
                : ChallengeTwistRule.allCases
            twistRule = pick(twistPool)
        }

        // 시간(분)
        let minutes: Int
        if let prev = previous, locks.isLocked(.minutes) {
            minutes = prev.minutes
        } else {
            minutes = cat == .sensoryReset ? pick([6, 8, 10]) : pick([6, 8, 10, 12])
        }

        // 영상 소스 & 태그
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        let staleTags = c.tagLastWatched.filter { ($0.value ?? .distantPast) < weekAgo }.map(\.key).sorted()
        let allTags = c.tagLastWatched.keys.sorted()

        let videoSource: ChallengeVideoSource
        var selectedTag: String? = nil
        var minRating = 0

        if cat == .sensoryReset {
            videoSource = .videoOff
        } else if let prev = previous, locks.isLocked(.videoSource), prev.videoSource != .videoOff {
            videoSource = prev.videoSource
            selectedTag = prev.tag
            minRating = prev.minRating
        } else {
            var sources: [ChallengeVideoSource] = [.staleClips, .topRated]
            if !allTags.isEmpty { sources.insert(.randomTag, at: 0) }
            if c.hasHeatmapPeaks { sources.append(.heatmapPeaks) }
            videoSource = pick(sources)
        }

        switch videoSource {
        case .randomTag:
            if selectedTag == nil {
                selectedTag = staleTags.isEmpty ? (allTags.isEmpty ? nil : pick(allTags)) : pick(staleTags)
            }
        case .staleClips:
            if selectedTag == nil, !staleTags.isEmpty {
                selectedTag = pick(staleTags)
            }
        case .topRated:
            minRating = 4
        case .heatmapPeaks, .videoOff:
            break
        }

        let title = buildTitle(
            category: cat,
            videoSource: videoSource,
            tag: selectedTag,
            tagLastWatched: c.tagLastWatched,
            minRating: minRating,
            preset: preset,
            stops: stops,
            minutes: minutes,
            finishGoal: finishGoal,
            playbackRate: playbackRate,
            twistRule: twistRule,
            now: now
        )

        return SoloChallenge(
            category: cat,
            title: title,
            minutes: minutes,
            stops: stops,
            preset: preset,
            tag: selectedTag,
            minRating: minRating,
            finishGoal: finishGoal,
            videoSource: videoSource,
            playbackRate: playbackRate,
            twistRule: twistRule
        )
    }

    private static func buildTitle(
        category: SoloChallenge.Category,
        videoSource: ChallengeVideoSource,
        tag: String?,
        tagLastWatched: [String: Date?],
        minRating: Int,
        preset: RhythmPreset?,
        stops: Int,
        minutes: Int,
        finishGoal: ChallengeFinishGoal,
        playbackRate: Double,
        twistRule: ChallengeTwistRule,
        now: Date
    ) -> String {
        if category == .sensoryReset {
            let goalSuffix = finishGoal == .nonRelease ? "비사정 엣징" : "리듬 완주"
            let twistText = twistRule == .none ? "" : " · \(twistRule.rawValue)"
            return "영상 OFF · 진동/이어폰 페이스 메이커만으로 \(minutes)분 \(goalSuffix)\(twistText)"
        }

        var parts: [String] = []
        if let t = tag {
            let days = tagLastWatched[t].flatMap { $0 }.map { Int(now.timeIntervalSince($0) / 86_400) }
            parts.append(days.map { "\($0)일 안 본 ‘\(t)’" } ?? "‘\(t)’")
        } else {
            parts.append(videoSource.rawValue)
        }
        if minRating > 0 && videoSource != .topRated { parts.append("별점 \(minRating)+") }
        let head = parts.joined(separator: " ")
        let rateText = playbackRate == 1.0 ? "" : " · \(String(format: "%.2gx", playbackRate))"
        let twistText = twistRule == .none ? "" : " · \(twistRule.rawValue)"
        let presetText = preset.map { "\($0.title) · " } ?? ""
        return "\(head) · \(presetText)\(finishGoal.rawValue) · 스톱 \(stops)회 · \(minutes)분\(rateText)\(twistText)"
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
    /// 완주하면 실행 화면이 닫힌 뒤에 다음 챌린지를 뽑음
    @State private var rerollAfterRun = false
    @Query private var heatmaps: [MediaWatchHeatmap]
    @State private var goalFilter: ChallengeGoalFilter = .all
    @State private var locks = ChallengeLocks()
    /// 영상 OFF가 아닌 미션에서 보관함 영상을 같이 틀지
    @AppStorage("challenge.media") private var mediaRaw = ChallengeMedia.shuffle.rawValue
    @AppStorage("challenge.autoLogLibido") private var autoLogLibido = true
    @State private var rolledMedia: ChallengeMedia = .random

    private var completedDays: [Date] { logs.filter(\.completed).map(\.date) }
    private var mediaChoice: ChallengeMedia { ChallengeMedia(rawValue: mediaRaw) ?? .shuffle }
    private var videoAllowed: Bool { challenge.map { $0.category == .rhythmControl } == true && !media.isEmpty }
    private var effectiveMedia: ChallengeMedia { mediaChoice == .shuffle ? rolledMedia : mediaChoice }

    var body: some View {
        OLEDScroll {
            BentoCard {
                SectionHeaderRow("목표 필터")
                ChipPicker(options: ChallengeGoalFilter.allCases, selection: $goalFilter,
                           title: { $0.rawValue }, color: AppTheme.neonViolet)
                MicroCaption("영상 ON 상태에서도 비사정 엣징을 고를 수 있어요.")
            }

            if let c = challenge {
                BentoCard(accent: c.finishGoal == .nonRelease ? AppTheme.neonCyan : AppTheme.neonViolet) {
                    HStack {
                        StatusPill(text: c.category.title, color: AppTheme.neonViolet, icon: c.category.symbol)
                        StatusPill(text: c.finishGoal.rawValue,
                                   color: c.finishGoal == .nonRelease ? AppTheme.neonCyan : AppTheme.neonAmber)
                        Spacer()
                        if !locks.locked.isEmpty {
                            Button("잠금 해제") { locks = .init() }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    Text(verbatim: c.title).font(.system(size: 19, weight: .bold)).foregroundStyle(AppTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let p = c.preset {
                        MicroCaption("페이스 메이커: \(p.title) — \(p.detail)")
                    }
                    if c.twistRule != .none {
                        MicroCaption("변주 룰: \(c.twistRule.detail)", color: AppTheme.neonAmber)
                    }
                    Hairline()
                    lockRow("목표", c.finishGoal.rawValue, slot: .goal)
                    lockRow("영상 소스", c.videoSource.rawValue + (c.tag.map { " (\($0))" } ?? ""), slot: .videoSource)
                    lockRow("페이스 메이커", c.preset?.title ?? "파도 변속", slot: .preset)
                    lockRow("스톱 횟수", "\(c.stops)회", slot: .stops)
                    lockRow("구간 배속", String(format: "%.2gx", c.playbackRate), slot: .playbackRate)
                    lockRow("변주 룰", c.twistRule.rawValue, slot: .twistRule)
                    lockRow("목표 시간", "\(c.minutes)분", slot: .minutes)
                    MicroCaption("잠금 아이콘을 누르면 그 조건만 고정하고 나머지만 다시 뽑아요.")
                }
            }

            if videoAllowed {
                BentoCard {
                    SectionHeaderRow("영상 재생 방식")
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
                Hairline()
                ToggleRow(title: "비사정 완료 시 달력 자동 기록",
                          caption: "비사정 엣징 챌린지를 완주하면 통합 활동 달력에 자동으로 1회 남겨요.",
                          isOn: $autoLogLibido, tint: AppTheme.neonCyan)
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
                PrimaryActionButton(title: locks.locked.isEmpty ? "다시 뽑기" : "잠금 외 다시 뽑기",
                                    icon: "dice", color: AppTheme.textPrimary, filled: false) { reroll() }
                PrimaryActionButton(title: "지금 시작", icon: "play.fill", color: AppTheme.neonViolet) { start() }
                    .disabled(challenge == nil)
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
        .fullScreenCover(item: Binding(get: { running.map(RunningChallenge.init) }, set: { if $0 == nil { running = nil } }),
                         onDismiss: {
                             currentLog = nil
                             if rerollAfterRun { rerollAfterRun = false; reroll() }
                         }) { r in
            runner(r.challenge)
        }
        .onChange(of: goalFilter) { _, f in
            if f != .all && locks.isLocked(.goal) { locks.toggle(.goal) }
            reroll()
        }
        .onAppear { if challenge == nil { reroll() } }
    }

    private func lockRow(_ label: String, _ value: String, slot: ChallengeLockSlot) -> some View {
        let locked = locks.isLocked(slot)
        return Button {
            locks.toggle(slot)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: label).font(AppTheme.caption).foregroundStyle(AppTheme.textSecondary)
                Spacer()
                Text(verbatim: value).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(locked ? AppTheme.neonAmber : AppTheme.textPrimary)
                    .lineLimit(1)
                Image(systemName: locked ? "lock.fill" : "lock.open")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(locked ? AppTheme.neonAmber : AppTheme.textTertiary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(value) \(locked ? "잠금" : "잠금 해제")")
    }

    struct RunningChallenge: Identifiable {
        let challenge: SoloChallenge
        var id: String { challenge.title }
    }

    private func feedFilter(for c: SoloChallenge) -> HighlightFeedBuilder.FeedFilter {
        switch c.videoSource {
        case .heatmapPeaks: return .heatmapPeaks
        case .topRated: return .topRated
        case .staleClips: return c.tag.map { .tag($0) } ?? .staleClips
        case .randomTag: return c.tag.map { .tag($0) } ?? .all
        case .videoOff: return .all
        }
    }

    @ViewBuilder
    private func runner(_ c: SoloChallenge) -> some View {
        switch c.category {
        case .highlightMix:
            HighlightShortsFeedView(
                filter: feedFilter(for: c),
                pacerPreset: c.preset,
                goal: (c.minutes, c.stops),
                baseRate: c.playbackRate,
                twistRule: c.twistRule
            ) { done in finish(done) }
        case .rhythmControl where videoAllowed && effectiveMedia != .off:
            videoRunner(c)
        case .rhythmControl, .sensoryReset:
            RhythmPacerStandaloneView(
                preset: c.preset ?? .waveInterval,
                minutes: c.minutes,
                twistRule: c.twistRule
            ) { done in finish(done) }
        }
    }

    /// 리듬 미션 + 보관함 영상 (랜덤 영상 / 하이라이트 릴 / 세로 피드)
    @ViewBuilder
    private func videoRunner(_ c: SoloChallenge) -> some View {
        let highlights = HighlightSource.build(items: media, clips: clips, heatmaps: heatmaps)
        switch effectiveMedia {
        case .feed where !highlights.isEmpty:
            HighlightShortsFeedView(
                filter: feedFilter(for: c),
                pacerPreset: c.preset ?? .waveInterval,
                goal: (c.minutes, c.stops),
                baseRate: c.playbackRate,
                twistRule: c.twistRule
            ) { done in finish(done) }
        case .highlight where !highlights.isEmpty:
            HighlightShortsFeedView(
                filter: feedFilter(for: c),
                loopClip: false,
                pacerPreset: c.preset ?? .waveInterval,
                goal: (c.minutes, c.stops),
                baseRate: c.playbackRate,
                twistRule: c.twistRule
            ) { done in finish(done) }
        default:
            if let item = media.randomElement() {
                ABLoopPlayerView(
                    mode: .single(item),
                    context: ctx,
                    pacerPreset: c.preset ?? .waveInterval,
                    pacerMinutes: c.minutes,
                    baseRate: c.playbackRate,
                    twistRule: c.twistRule
                ) { done in finish(done) }
            }
        }
    }

    private func reroll() {
        let hasPeaks = heatmaps.contains { $0.buckets.contains { $0 > 0 } }
        let hasHighlights = !clips.isEmpty || hasPeaks
        rolledMedia = (hasHighlights ? [.random, .highlight, .feed] : [ChallengeMedia.random]).randomElement() ?? .random
        var tagLast: [String: Date?] = [:]
        for m in media {
            for t in m.tags {
                let prev = tagLast[t] ?? nil
                tagLast[t] = [prev, m.lastPlayedAt].compactMap { $0 }.max()
            }
        }
        let state = LibidoStateEngine.evaluate(LibidoQuickLog.input(context: ctx).0).state
        let context = SoloChallengeDirector.Context(
            tagLastWatched: tagLast,
            clipCount: clips.count,
            state: state,
            goalFilter: goalFilter,
            hasHeatmapPeaks: hasPeaks
        )
        challenge = SoloChallengeDirector.make(context, previous: challenge, locks: locks)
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
        guard let log = currentLog, SoloChallengeDirector.acceptsResult(alreadyCompleted: log.completed) else { return }
        log.completed = done
        try? ctx.save()
        if done {
            if autoLogLibido, running?.finishGoal == .nonRelease {
                LibidoQuickLog.record(type: .soloEdgingOnly, context: ctx)
            }
            // 예전엔 여기서 바로 다시 뽑아서, 열려 있던 실행 화면이 다른 실행기로 바뀌고
            // 사라지는 화면이 '실패'를 보내 완주 기록을 덮어썼음 → 화면이 닫힌 뒤에 뽑음
            rerollAfterRun = true
        }
    }
}
