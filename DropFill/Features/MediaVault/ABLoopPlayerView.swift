import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// AVPlayerLayer를 그대로 보여 주는 화면
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

/// 한 손 조작 A-B 반복 플레이어
struct ABLoopPlayerView: View {
    @StateObject private var m: ABPlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    private let speaker = SpeakerGuard.shared
    @State private var controls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showClips = false
    @State private var dragStart: (brightness: CGFloat, volume: Float)?
    @StateObject private var pacer = RhythmPacerEngine(preset: .edgingBreak, durationMin: 15)
    @State private var showPacer = false
    @State private var showPacerSettings = false
    @State private var reported = false
    /// 오늘의 챌린지에서 열 때: 페이스 메이커를 이 프리셋·시간으로 바로 켜고, 끝나면 알려 줌
    private let challengePreset: RhythmPreset?
    private let challengeMinutes: Int?
    private let onFinish: ((Bool) -> Void)?

    init(mode: ABPlayerModel.Mode, context: ModelContext, pacerPreset: RhythmPreset? = nil, pacerMinutes: Int? = nil,
         onFinish: ((Bool) -> Void)? = nil) {
        _m = StateObject(wrappedValue: ABPlayerModel(mode: mode, context: context))
        challengePreset = pacerPreset
        challengeMinutes = pacerMinutes
        self.onFinish = onFinish
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(player: m.player).ignoresSafeArea()
                .blur(radius: showPacer && pacer.inBreak ? 30 : 0)
            if showPacer { EdgePulseOverlayView(engine: pacer) }
            gestureLayer
            if controls { controlsLayer.transition(.opacity) }
            if let left = m.breathingLeft { breathingOverlay(left) }
            if phase != .active { PrivacyCover() }
        }
        .overlay(alignment: .top) {
            if let t = m.toast {
                Text(t).font(.footnote.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 60)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: controls)
        .animation(.snappy, value: m.toast)
        .statusBarHidden(!controls)
        .persistentSystemOverlays(controls ? .automatic : .hidden)
        .sheet(isPresented: $showClips) { ClipListSheet(model: m) }
        .sheet(isPresented: $showPacerSettings) { PacerCustomizeSheet(engine: pacer, media: m.currentMediaFile) }
        .onAppear {
            scheduleHide()
            if m.muted { m.flash("스피커라 무음으로 시작해요") }
            if let p = challengePreset {
                pacer.preset = p
                if let mins = challengeMinutes { pacer.durationMin = mins }
                showPacer = true
                pacer.start()
            }
        }
        .onDisappear {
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
            pacer.rateFactor = b ? ABPlayerModel.boostRate : 1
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
            // 음악 맞춤일 땐 영상과 같이 멈추고, 다시 재생할 때 박자를 영상 시간에 맞춤
            guard showPacer, pacer.source == .music else { return }
            if playing { pacer.alignToVideo(time: m.exactPlaybackTime); pacer.start() } else { pacer.pause() }
        }
        .onChange(of: pacer.inBreak) { _, b in
            // 임계점 브레이크 정지 구간: 영상도 멈췄다가 다시
            if b { m.pause() } else if m.breathingLeft == nil { m.play() }
        }
        .onChange(of: phase) { _, p in
            // 앱이 뒤로 가면 바로 멈추고 소리 끔
            if p != .active { m.pause() }
        }
        // 이어폰을 빼면 바로 무음, 끼우면 소리 켬 (안전장치가 켜져 있을 때)
        .onChange(of: speaker.headphones) { _, h in
            guard speaker.enabled else { return }
            m.muted = !h
            m.flash(h ? "이어폰 연결 · 소리 켬" : "스피커 · 무음")
        }
    }

    // MARK: 제스처: 좌·우 두 번 탭 ±5초, 2초 길게 누르면 1.5배속, 왼쪽 위아래 드래그로 밝기

    private var gestureLayer: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                zone(left: true, height: geo.size.height)
                zone(left: false, height: geo.size.height)
            }
        }
        .ignoresSafeArea()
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
                        guard left, abs(v.translation.height) > abs(v.translation.width) else { return }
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

    // MARK: 컨트롤

    private var controlsLayer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("닫기")
                Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(1).foregroundStyle(.white)
                Spacer()
                Button {
                    showPacer.toggle()
                    if showPacer { pacer.start() } else { pacer.pause() }
                } label: {
                    Image(systemName: "metronome").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
                }
                .glassEffect(showPacer ? Glass.regular.tint(Color.purple.opacity(0.5)).interactive() : Glass.regular.interactive(), in: .circle)
                .accessibilityLabel("페이스 메이커")
                Button { m.muted.toggle(); scheduleHide() } label: {
                    Image(systemName: m.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(m.muted ? "소리 켜기" : "음소거")
                Button { showClips = true } label: {
                    Image(systemName: "list.bullet").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("구간 목록")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Spacer()

            // 버튼 모양은 AVPlayer 실제 상태를 따름: 준비 중이면 불러오는 표시, 멈춰 있으면 항상 재생 버튼
            Button { m.toggle(); scheduleHide() } label: {
                ZStack {
                    if m.display == .loading {
                        ProgressView().controlSize(.large).tint(.white)
                    } else {
                        Image(systemName: m.display == .playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .semibold))
                    }
                }
                .frame(width: 76, height: 76)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(m.display == .paused ? "재생" : "일시정지")

            Spacer()

            VStack(spacing: 12) {
                if showPacer { PacerMiniControls(engine: pacer) { showPacerSettings = true } }
                HeatmapTimeline(model: m) { scheduleHide() }
                HStack {
                    PlayTimeText(model: m)
                    Spacer()
                    Button { m.jumpToPeak(); scheduleHide() } label: {
                        Label("자동 하이라이트", systemImage: "flame").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    Button { m.markAB(); scheduleHide() } label: {
                        Text(m.aMark == nil ? "A 설정" : "B 설정").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .tint(m.aMark == nil ? nil : .orange)
                    Spacer()
                    Text(format(m.duration)).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                thumbBar
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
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

    private func breathingOverlay(_ left: Int) -> some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            VStack(spacing: 22) {
                Circle()
                    .fill(Color.blue.opacity(0.25))
                    .frame(width: 180, height: 180)
                    .scaleEffect(m.breathIn ? 1.0 : 0.62)
                    .animation(.easeInOut(duration: 4), value: m.breathIn)
                    .overlay {
                        Text(m.breathIn ? "들숨 · 골반 힘 빼기" : "날숨")
                            .font(.headline)
                    }
                Text("\(left)초").font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                Text("충동이 가라앉으면 자동으로 다시 재생해요").font(.subheadline).foregroundStyle(.secondary)
                Button("지금 재개") { m.endBreathing() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            }
        }
        .transition(.opacity)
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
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
