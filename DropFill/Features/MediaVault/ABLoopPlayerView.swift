import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// 한 손 조작 A-B 반복 플레이어 (가로 회전 지원 + 정중앙 일시정지 UI 제거)
struct ABLoopPlayerView: View {
    @StateObject private var m: ABPlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    private let speaker = SpeakerGuard.shared
    private let videoFill = VideoFillSettings.shared
    @GestureState private var pinching = false
    @State private var controls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showClips = false
    @State private var pendingClipFeed = false
    @State private var showClipFeed = false
    @State private var dragStart: (brightness: CGFloat, volume: Float)?
    @StateObject private var pacer = RhythmPacerEngine(preset: .edgingBreak, durationMin: 15)
    @State private var showPacer = false
    @State private var showPacerSettings = false
    @State private var pausedPacerByScene = false
    @State private var reported = false
    @State private var blindRemainingSec = 0
    @State private var blindTask: Task<Void, Never>?
    /// 오늘의 챌린지에서 열 때: 페이스 메이커를 이 프리셋·시간·배속·변주 룰로 바로 켜고, 끝나면 알려 줌
    private let challengePreset: RhythmPreset?
    private let challengeMinutes: Int?
    private let baseRate: Double
    private let twistRule: ChallengeTwistRule
    private let onFinish: ((Bool) -> Void)?

    init(mode: ABPlayerModel.Mode, context: ModelContext, pacerPreset: RhythmPreset? = nil, pacerMinutes: Int? = nil,
         baseRate: Double = 1.0, twistRule: ChallengeTwistRule = .none,
         onFinish: ((Bool) -> Void)? = nil) {
        _m = StateObject(wrappedValue: ABPlayerModel(mode: mode, context: context))
        challengePreset = pacerPreset
        challengeMinutes = pacerMinutes
        self.baseRate = baseRate
        self.twistRule = twistRule
        self.onFinish = onFinish
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                VideoSurface(player: m.player, fill: videoFill.fill, followPerson: videoFill.followPerson).ignoresSafeArea()
                    .blur(radius: (showPacer && pacer.inBreak) || m.breathingLeft != nil || blindRemainingSec > 0 ? 30 : 0)
                if showPacer { EdgePulseOverlayView(engine: pacer) }
                gestureLayer
                if controls { controlsLayer(isLandscape: isLandscape).transition(.opacity) }

                // 상단 상태·쿨다운·토스트를 단일 VStack으로 배치해 서로 겹치지 않게 함
                VStack(spacing: 8) {
                    if (m.display == .paused || m.display == .loading) && m.breathingLeft == nil && !(showPacer && pacer.inBreak) {
                        HStack {
                            Button { m.toggle(); scheduleHide() } label: {
                                HStack(spacing: 5) {
                                    if m.display == .loading {
                                        ProgressView().controlSize(.mini).tint(.white)
                                        Text(verbatim: "불러오는 중").font(.system(size: 11, weight: .semibold))
                                    } else {
                                        Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold))
                                        Text(verbatim: "일시정지").font(.system(size: 11, weight: .semibold))
                                    }
                                }
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .glassEffect(.regular, in: .capsule)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                    }

                    if showPacer && pacer.inBreak {
                        CooldownGuideCapsule(remaining: pacer.breakRemainingSec, total: 20, breathIn: pacer.breathIn)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if let left = m.breathingLeft {
                        CooldownGuideCapsule(remaining: left, total: m.cooldownSec, breathIn: m.breathIn) {
                            m.endBreathing()
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if let t = m.toast {
                        Text(verbatim: t).font(.footnote.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .glassEffect(.regular, in: .capsule)
                            .transition(.opacity)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, controls ? 58 : 14)

                if blindRemainingSec > 0 && m.breathingLeft == nil {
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
                        .padding(.bottom, isLandscape ? 72 : 120)
                    }
                }
                if phase != .active { PrivacyCover() }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: controls)
        .animation(.snappy, value: m.toast)
        .statusBarHidden(!controls)
        .persistentSystemOverlays(controls ? .automatic : .hidden)
        .sheet(isPresented: $showClips, onDismiss: {
            if pendingClipFeed {
                pendingClipFeed = false
                OrientationController.shared.lockPortrait()
                showClipFeed = true
            }
        }) {
            ClipListSheet(model: m) {
                m.pause()
                pacer.pause()
                pendingClipFeed = true
                showClips = false
            }
        }
        .fullScreenCover(isPresented: $showClipFeed, onDismiss: {
            OrientationController.shared.unlockForPlayer()
        }) {
            if let id = m.mediaID {
                HighlightShortsFeedView(filter: .currentMedia(id), orderMode: .sequential)
            }
        }
        .sheet(isPresented: $showPacerSettings) { PacerCustomizeSheet(engine: pacer, media: m.currentMediaFile) }
        .onAppear {
            OrientationController.shared.unlockForPlayer()
            m.baseRate = baseRate
            pacer.rateFactor = baseRate
            if twistRule == .reverseKegel30s { m.cooldownSec = max(30, m.cooldownSec) }
            scheduleHide()
            if m.muted { m.flash("스피커라 무음으로 시작해요") }
            if let p = challengePreset {
                pacer.preset = p
                if let mins = challengeMinutes { pacer.durationMin = mins }
                showPacer = true
                _ = HapticCoachEngine.shared.ensureRunning()
                pacer.start()
            }
            if twistRule == .blindMinute { startBlindMinute() }
        }
        .onDisappear {
            blindTask?.cancel()
            OrientationController.shared.lockPortrait()
            m.stop(); pacer.pause()
            if onFinish != nil && !reported { reported = true; onFinish?(false) }
        }
        .onChange(of: pacer.finished) { _, done in
            guard done, onFinish != nil, !reported else { return }
            reported = true
            m.flash("챌린지 완주!")
            onFinish?(true)
        }
        .onChange(of: m.boost) { _, b in
            pacer.rateFactor = b ? max(baseRate, ABPlayerModel.boostRate) : baseRate
            if pacer.source == .music { pacer.alignToVideo(time: m.exactPlaybackTime) }
        }
        .onChange(of: pacer.musicBPM) { _, _ in
            guard showPacer, pacer.source == .music else { return }
            pacer.alignToVideo(time: m.exactPlaybackTime)
            if m.isPlaying { pacer.start() }
        }
        // 음악 맞춤: 매초 영상 시간에 박을 다시 맞춤 (건너뛰기·구간 반복에도 어긋나지 않게)
        .onChange(of: Int(m.currentTime)) { _, _ in
            if showPacer, pacer.source == .music, m.isPlaying { pacer.alignToVideo(time: m.exactPlaybackTime) }
        }
        .onChange(of: m.isPlaying) { _, playing in
            // 앱이 뒤로 갔을 때 같이 멈춘 페이스 메이커는 영상을 다시 재생할 때 함께 이어서 돎
            if playing && pausedPacerByScene {
                pausedPacerByScene = false
                if showPacer {
                    if pacer.source == .music { pacer.alignToVideo(time: m.exactPlaybackTime) }
                    _ = HapticCoachEngine.shared.ensureRunning()
                    pacer.start()
                }
                return
            }
            // 음악 맞춤일 땐 영상과 같이 멈추고, 다시 재생할 때 박자를 영상 시간에 맞춤
            guard showPacer, pacer.source == .music else { return }
            if playing { pacer.alignToVideo(time: m.exactPlaybackTime); pacer.start() } else { pacer.pause() }
        }
        .onChange(of: pacer.inBreak) { _, b in
            // 임계점 브레이크 정지 구간: 영상도 멈췄다가 다시
            if b { m.pause() } else if m.breathingLeft == nil { m.play() }
        }
        .onChange(of: phase) { _, p in
            // 앱이 뒤로 가면 바로 멈추고 소리·진동 끔
            if p != .active {
                m.pause()
                if pacer.running {
                    pausedPacerByScene = true
                    pacer.pause()
                }
            } else if pausedPacerByScene {
                // 예전엔 여기서 페이스 메이커만 다시 돌아 영상은 멈춘 채 진동·소리만 났음
                m.flash("재생하면 페이스 메이커도 이어서 돌아요")
            }
        }
        // 이어폰을 빼면 바로 무음, 끼우면 소리 켬 (안전장치가 켜져 있을 때)
        .onChange(of: speaker.headphones) { _, h in
            guard speaker.enabled else { return }
            m.muted = !h
            m.flash(h ? "이어폰 연결 · 소리 켬" : "스피커 · 무음")
        }
    }

    // MARK: 제스처: 좌·우 두 번 탭 ±5초, 2초 길게 누르면 1.5배속, 왼쪽 위아래 드래그로 밝기, 두 손가락 벌리기·오므리기로 9:16 채우기

    private var gestureLayer: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                zone(left: true, height: geo.size.height)
                zone(left: false, height: geo.size.height)
            }
            .simultaneousGesture(
                MagnifyGesture(minimumScaleDelta: 0.04)
                    .updating($pinching) { _, state, _ in state = true }
                    .onEnded { v in
                        guard let msg = videoFill.pinch(v.magnification) else { return }
                        let landscape = geo.size.width > geo.size.height
                        m.flash(landscape && videoFill.fill ? "\(msg) · 세로로 볼 때 적용" : msg)
                    }
            )
        }
        .ignoresSafeArea()
        .onChange(of: pinching) { _, p in
            // 두 손가락 중 하나가 왼쪽에서 밝기 끌기로 잡혔으면 원래 밝기로 되돌림
            if p, let s = dragStart { setBrightness(s.brightness); dragStart = nil }
        }
    }

    private func zone(left: Bool, height: CGFloat) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { m.skip(left ? -5 : 5); m.flash(left ? "−5초" : "+5초") }
            .onTapGesture { controls.toggle(); scheduleHide() }
            // 2초 이상 눌러야 빨라짐 (onPressingChanged는 손이 닿자마자 불려서 잠깐 눌러도 빨라지던 문제)
            .onLongPressGesture(minimumDuration: 2.0, maximumDistance: 30, perform: {
                m.boost = true
                m.flash("1.5배속")
            }, onPressingChanged: { pressing in
                if !pressing && m.boost { m.boost = false }
            })
            .gesture(
                DragGesture(minimumDistance: 24)
                    // 왼쪽 위아래 = 밝기만. 오른쪽 볼륨 끌기는 실수로 소리를 키울 수 있어서 없앰 (볼륨은 옆 버튼으로)
                    .onChanged { v in
                        guard left, !pinching, abs(v.translation.height) > abs(v.translation.width) else { return }
                        if dragStart == nil { dragStart = (currentBrightness(), m.volume) }
                        let delta = -v.translation.height / max(200, height * 0.6)
                        setBrightness((dragStart?.brightness ?? 0.5) + delta)
                    }
                    .onEnded { _ in
                        if left && dragStart != nil { m.flash("밝기 \(Int(currentBrightness() * 100))%") }
                        dragStart = nil
                    }
            )
    }

    private var screen: UIScreen? {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen
    }

    private func currentBrightness() -> CGFloat { screen?.brightness ?? 0.5 }
    private func setBrightness(_ v: CGFloat) { screen?.brightness = min(1, max(0, v)) }

    private func scheduleHide() {
        hideTask?.cancel()
        guard controls else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, m.isPlaying { controls = false }
        }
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

    // MARK: 컨트롤

    private func controlsLayer(isLandscape: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 40)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("닫기")
                Text(verbatim: m.title).font(.subheadline.weight(.semibold)).lineLimit(1).foregroundStyle(.white)
                if twistRule == .nonDominantHand {
                    StatusPill(text: "비주손", color: AppTheme.neonAmber)
                }
                Spacer(minLength: 4)
                Button {
                    OrientationController.shared.toggleOrientation(currentIsLandscape: isLandscape)
                    m.flash(isLandscape ? "세로 화면으로 전환해요" : "가로 화면으로 전환해요")
                    scheduleHide()
                } label: {
                    Image(systemName: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 40, height: 40)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(isLandscape ? "세로 전환" : "가로 전환")
                Button {
                    showPacer.toggle()
                    pausedPacerByScene = false
                    if showPacer {
                        _ = HapticCoachEngine.shared.ensureRunning()
                        pacer.start()
                    } else {
                        pacer.pause()
                    }
                } label: {
                    Image(systemName: "metronome").font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 40)
                }
                .glassEffect(showPacer ? Glass.regular.tint(Color.purple.opacity(0.5)).interactive() : Glass.regular.interactive(), in: .circle)
                .accessibilityLabel("페이스 메이커")
                Button { m.muted.toggle(); scheduleHide() } label: {
                    Image(systemName: m.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 40)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(m.muted ? "소리 켜기" : "음소거")
                Button { showClips = true } label: {
                    Image(systemName: "list.bullet").font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 40)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("구간 목록")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Spacer()

            VStack(spacing: isLandscape ? 8 : 12) {
                if showPacer { PacerMiniControls(engine: pacer) { showPacerSettings = true } }
                HeatmapTimeline(model: m) { scheduleHide() }
                if isLandscape {
                    landscapeBottomBar
                } else {
                    portraitMetaRow
                    thumbBar
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, isLandscape ? 6 : 10)
        }
    }

    private var portraitMetaRow: some View {
        HStack(spacing: 8) {
            playPauseButton
            PlayTimeText(model: m)
            Spacer()
            Button { m.jumpToPeak(); scheduleHide() } label: {
                Label("자동 하이라이트", systemImage: "flame").font(.caption.weight(.semibold))
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            Button { m.markAB(); scheduleHide() } label: {
                Text(verbatim: m.aMark == nil ? "A 설정" : "B 설정").font(.caption.weight(.semibold))
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .tint(m.aMark == nil ? nil : .orange)
            Spacer()
            Text(format(m.duration)).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.85))
    }

    /// 가로 모드 전용 컴팩트 1줄 하단 컨트롤 바 (영상 시야 확보)
    private var landscapeBottomBar: some View {
        HStack(spacing: 8) {
            playPauseButton
            PlayTimeText(model: m)
            Text(verbatim: "/ \(format(m.duration))").monospacedDigit().foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 4)
            compactIcon("backward.end.fill", "이전 하이라이트") { m.adjacentClip(-1) }
            compactIcon("repeat", m.loop == nil ? "A-B 루프" : "루프 끄기", active: m.loop != nil) { m.toggleLoop() }
            compactIcon("forward.end.fill", "다음 하이라이트") { m.adjacentClip(1) }
            compactIcon("flame", "자동 하이라이트") { m.jumpToPeak() }
            Button { m.markAB(); scheduleHide() } label: {
                Text(verbatim: m.aMark == nil ? "A" : "B").font(.caption.weight(.bold)).frame(width: 32, height: 32)
            }
            .glassEffect(m.aMark == nil ? Glass.regular.interactive() : Glass.regular.tint(Color.orange.opacity(0.6)).interactive(), in: .circle)
            compactIcon("hand.raised.fill", "엣징 스톱", tint: .red) { m.edgingStop() }
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.9))
    }

    private var playPauseButton: some View {
        Button { m.toggle(); scheduleHide() } label: {
            Group {
                if m.display == .loading {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: m.display == .playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                }
            }
            .frame(width: 34, height: 34)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(m.display == .paused ? "재생" : "일시정지")
    }

    private func compactIcon(_ icon: String, _ label: String, active: Bool = false, tint: Color? = nil,
                             action: @escaping () -> Void) -> some View {
        Button { action(); scheduleHide() } label: {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).frame(width: 34, height: 34)
        }
        .glassEffect(glass(active: active, tint: tint), in: .circle)
        .accessibilityLabel(label)
    }

    /// 아래 엄지 영역: 이전 하이라이트 · A-B 루프 · 다음 하이라이트 · 엣징 스톱
    private var thumbBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                thumb("backward.end.fill", "이전 하이라이트") { m.adjacentClip(-1) }
                thumb("repeat", m.loop == nil ? "A-B 루프" : "루프 끄기", active: m.loop != nil) { m.toggleLoop() }
                thumb("forward.end.fill", "다음 하이라이트") { m.adjacentClip(1) }
                thumb("hand.raised.fill", "엣징 스톱", tint: .red) { m.edgingStop() }
            }
        }
    }

    private func thumb(_ icon: String, _ label: String, active: Bool = false, tint: Color? = nil,
                       action: @escaping () -> Void) -> some View {
        Button { action(); scheduleHide() } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                Text(label).font(.caption2.weight(.medium))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 58)
        }
        .glassEffect(glass(active: active, tint: tint), in: .rect(cornerRadius: 18))
        .accessibilityLabel(label)
    }

    private func glass(active: Bool, tint: Color?) -> Glass {
        if active { return Glass.regular.tint(Color.orange.opacity(0.7)).interactive() }
        if let t = tint { return Glass.regular.tint(t.opacity(0.55)).interactive() }
        return Glass.regular.interactive()
    }

    private func format(_ s: Double) -> String { playTime(s) }
}

func playTime(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s)
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                     : String(format: "%d:%02d", t / 60, t % 60)
}

/// 재생 시각만 따로 그려서, 시간이 흐를 때 이 글자만 다시 그림
private struct PlayTimeText: View {
    let model: ABPlayerModel
    var body: some View { Text(playTime(model.currentTime)).monospacedDigit() }
}

/// 재생 막대: 배경에 많이 본 구간(빨강 히트맵), 저장한 구간(주황), A 지점 표시
private struct HeatmapTimeline: View {
    let model: ABPlayerModel
    var onInteract: () -> Void
    @State private var scrub: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let dur = max(model.duration, 1)
            let maxCount = max(1, model.buckets.max() ?? 1)
            let pos = (scrub ?? model.currentTime) / dur
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18)).frame(height: 6)
                // 히트맵
                ForEach(Array(model.buckets.enumerated()), id: \.offset) { i, c in
                    if c > 0 {
                        let x = HeatmapMath.seconds(of: i) / dur * w
                        Rectangle()
                            .fill(Color.red.opacity(0.15 + 0.65 * Double(c) / Double(maxCount)))
                            .frame(width: max(2, HeatmapMath.bucketSeconds / dur * w), height: 14)
                            .offset(x: x)
                    }
                }
                // 저장한 구간
                ForEach(model.clips) { c in
                    Capsule().fill(Color.orange.opacity(0.85))
                        .frame(width: max(3, (c.endSec - c.startSec) / dur * w), height: 4)
                        .offset(x: c.startSec / dur * w, y: 10)
                }
                if let a = model.aMark {
                    Rectangle().fill(Color.orange).frame(width: 2, height: 18).offset(x: a / dur * w)
                }
                Capsule().fill(.white).frame(width: max(0, min(w, pos * w)), height: 6)
                Circle().fill(.white).frame(width: 16, height: 16).offset(x: min(w, max(0, pos * w)) - 8)
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in scrub = min(dur, max(0, v.location.x / w * dur)); onInteract() }
                    .onEnded { _ in if let s = scrub { model.seek(s) }; scrub = nil }
            )
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("재생 위치")
        .accessibilityAdjustableAction { dir in model.skip(dir == .increment ? 5 : -5) }
    }
}

/// 이 영상의 A-B 구간 목록
private struct ClipListSheet: View {
    let model: ABPlayerModel
    var onOpenFeed: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !model.clips.isEmpty, let onOpenFeed {
                    Section {
                        Button {
                            onOpenFeed()
                        } label: {
                            Label("이 영상 클립 세로 피드로 보기", systemImage: "rectangle.stack.fill")
                                .foregroundStyle(AppTheme.neonViolet)
                        }
                    }
                }
                if model.clips.isEmpty {
                    Text("A 설정 → B 설정을 누르면 구간이 저장돼요.").foregroundStyle(.secondary)
                }
                ForEach(model.clips) { c in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("이름", text: Binding(get: { c.label }, set: { c.label = $0 }))
                            Spacer()
                            Text("\(time(c.startSec))–\(time(c.endSec))").font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            ForEach(1...5, id: \.self) { n in
                                Image(systemName: n <= c.rating ? "star.fill" : "star")
                                    .foregroundStyle(n <= c.rating ? Color.yellow : Color.secondary)
                                    .onTapGesture { c.rating = (c.rating == n ? 0 : n) }
                            }
                            Spacer()
                            Button("재생") { model.playClip(c); dismiss() }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    .swipeActions { Button("삭제", role: .destructive) { model.deleteClip(c) } }
                }
            }
            .oledBackground()
            .navigationTitle("구간")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}
