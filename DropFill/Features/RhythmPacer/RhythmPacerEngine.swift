import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

/// 마스터 클럭: 현재 BPM에 맞춰 비트마다 화면 테두리 펄스·햅틱·이어폰 톤을 함께 낸다
/// 클럭은 20ms마다 돌지만 화면용 값(경과 초·BPM)은 보이는 숫자가 바뀔 때만 갱신
@MainActor
@Observable
final class RhythmPacerEngine: ObservableObject {
    var preset: RhythmPreset { didSet { rebuild() } }
    var durationMin: Int { didSet { rebuild() } }
    var edgePulse = true
    var haptic = true
    var audio = true
    /// 사용자가 ±10씩 더한 값
    var offset = 0.0

    private(set) var running = false
    /// 화면용 경과 시간 (초 단위)
    private(set) var elapsed = 0.0
    /// 화면용 BPM (정수 단위)
    private(set) var bpm = 0.0
    private(set) var beat = 0
    private(set) var inBreak = false
    private(set) var breakRemainingSec = 0
    private(set) var breathIn = true
    private(set) var finished = false

    /// 박자를 어디서 정할지: 패턴(프리셋) / 고정 BPM / 영상 음악 BPM
    enum Source: String, CaseIterable, Identifiable {
        case preset, custom, music
        var id: String { rawValue }
        var title: String { self == .preset ? "패턴" : self == .custom ? "고정 BPM" : "음악 맞춤" }
    }

    /// 매번 '패턴'으로 시작 (챌린지·독립 화면은 패턴 시간으로 끝나야 해서 저장하지 않음)
    var source: Source = .preset {
        didSet { offset = 0 }
    }
    var customBPM: Double = UserDefaults.standard.object(forKey: "pacer.customBPM") as? Double ?? 90 {
        didSet { UserDefaults.standard.set(customBPM, forKey: "pacer.customBPM") }
    }
    /// 영상 음악에서 찾은 템포와 첫 박 위치(영상 초)
    var musicBPM: Double?
    var musicFirstBeat = 0.0
    /// 0 = 템포에 따라 자동 색, 1… = PacerColors 순서
    var colorIndex: Int = UserDefaults.standard.integer(forKey: "pacer.color") {
        didSet { UserDefaults.standard.set(colorIndex, forKey: "pacer.color") }
    }
    var intensity: Double = UserDefaults.standard.object(forKey: "pacer.intensity") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(intensity, forKey: "pacer.intensity") }
    }
    /// 영상 배속 (1.5배로 보면 박자도 1.5배)
    var rateFactor = 1.0

    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var curve: RhythmCurve
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var sinceBeat = 0.0
    @ObservationIgnored private var recoveryHookID: UUID?

    init(preset: RhythmPreset = .gradualBuild, durationMin: Int = 8) {
        self.preset = preset
        self.durationMin = durationMin
        curve = RhythmCurve(preset: preset, duration: Double(durationMin) * 60)
    }

    /// 패턴이 아닐 때의 박자 (배속 반영)
    var fixedBPM: Double {
        let base = source == .music ? (musicBPM ?? customBPM) : customBPM
        return min(220, max(30, base * rateFactor + offset))
    }

    /// 음악 맞춤: 영상의 지금 위치에서 다음 박이 언제인지 계산해 박자를 맞춤
    func alignToVideo(time t: Double) {
        guard let m = musicBPM, m > 0 else { return }
        let period = 60 / m                                  // 영상 초 기준 한 박
        var phase = (t - musicFirstBeat).truncatingRemainder(dividingBy: period)
        if phase < 0 { phase += period }
        let toNext = (period - phase) / max(rateFactor, 0.1)   // 실제 시간
        sinceBeat = max(0, 60 / fixedBPM - toNext)
    }

    var remaining: Double { max(0, Double(durationMin) * 60 - elapsed) }

    private func rebuild() {
        curve = RhythmCurve(preset: preset, duration: Double(durationMin) * 60)
    }

    func start() {
        guard !running else { return }
        if finished { elapsed = 0; clock = 0; finished = false; beat = 0 }
        running = true
        if haptic { _ = HapticCoachEngine.shared.ensureRunning() }
        if recoveryHookID == nil {
            recoveryHookID = HapticCoachEngine.shared.registerRecoveryHook { [weak self] in
                guard let self, self.running else { return }
                if self.haptic { _ = HapticCoachEngine.shared.ensureRunning() }
                if self.inBreak && (self.haptic || self.audio) {
                    TrainingCue.breath(4, inhale: self.breathIn)
                }
            }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        let clock = ContinuousClock()
        task = Task { [weak self] in
            var last = clock.now
            var lastBreathPhase = -1
            while let self, self.running, !Task.isCancelled {
                try? await clock.sleep(for: .milliseconds(10))
                let now = clock.now
                let dt = Double((now - last).components.attoseconds) / 1e18 + Double((now - last).components.seconds)
                last = now
                self.clock += dt
                if self.clock.rounded(.down) != self.elapsed { self.elapsed = self.clock.rounded(.down) }

                // 고정 BPM · 음악 맞춤: 쉬는 구간 없이 같은 박자 (시간 제한 없음)
                if self.source != .preset {
                    if self.inBreak { self.inBreak = false }
                    let b = self.fixedBPM
                    if b.rounded() != self.bpm { self.bpm = b.rounded() }
                    self.sinceBeat += dt
                    if self.sinceBeat >= 60.0 / b {
                        self.sinceBeat -= 60.0 / b
                        if self.sinceBeat > 60.0 / b { self.sinceBeat = 0 }
                        self.beat += 1
                        self.fireBeat(b)
                    }
                    continue
                }

                if self.clock >= Double(self.durationMin) * 60 { self.finish(); break }

                let br = self.curve.isBreak(at: self.clock)
                if br != self.inBreak {
                    self.inBreak = br
                    self.sinceBeat = 0
                    if !br && self.breakRemainingSec != 0 { self.breakRemainingSec = 0 }
                }
                if br {
                    let rem = max(1, 20 - Int(self.clock.truncatingRemainder(dividingBy: 80) - 60))
                    if rem != self.breakRemainingSec { self.breakRemainingSec = rem }
                    // 정지 구간: 4초 들숨 / 4초 날숨 호흡 웨이브
                    let phase = Int(self.clock.truncatingRemainder(dividingBy: 80) - 60) / 4
                    if phase != lastBreathPhase {
                        lastBreathPhase = phase
                        self.breathIn = phase % 2 == 0
                        if self.haptic || self.audio { TrainingCue.breath(4, inhale: self.breathIn) }
                    }
                    if self.bpm != 0 { self.bpm = 0 }
                    continue
                }
                lastBreathPhase = -1
                let b = min(180, max(40, (self.curve.bpm(at: self.clock) + self.offset) * self.rateFactor))
                if b.rounded() != self.bpm { self.bpm = b.rounded() }
                self.sinceBeat += dt
                if self.sinceBeat >= 60.0 / b {
                    self.sinceBeat = 0
                    self.beat += 1
                    self.fireBeat(b)
                }
            }
        }
    }

    private func fireBeat(_ b: Double) {
        let prev = TrainingCue.mode
        // 이 화면의 햅틱·소리 스위치를 반영
        switch (haptic, audio) {
        case (true, true): TrainingCue.mode = .both
        case (false, true): TrainingCue.mode = .audioOnly
        case (true, false): TrainingCue.mode = .off
        case (false, false): return
        }
        TrainingCue.beat(bpm: b)
        TrainingCue.mode = prev
    }

    func pause() {
        running = false
        task?.cancel()
        HapticCoachEngine.shared.unregisterRecoveryHook(recoveryHookID)
        recoveryHookID = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func toggle() { running ? pause() : start() }

    func finish() {
        running = false
        finished = true
        inBreak = false
        breakRemainingSec = 0
        task?.cancel()
        HapticCoachEngine.shared.unregisterRecoveryHook(recoveryHookID)
        recoveryHookID = nil
        TrainingCue.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func nudge(_ d: Double) { offset = min(60, max(-60, offset + d)) }

    func reset() {
        pause()
        elapsed = 0
        clock = 0
        beat = 0
        offset = 0
        finished = false
        inBreak = false
        rebuild()
    }
}

/// BPM에 따라 파랑 → 보라 → 따뜻한 빨강
func pulseColor(_ bpm: Double) -> Color {
    let p = min(1, max(0, (bpm - 55) / 80))
    if p < 0.5 {
        let t = p / 0.5
        return Color(red: 0.25 + 0.35 * t, green: 0.45 - 0.25 * t, blue: 1.0 - 0.1 * t)
    }
    let t = (p - 0.5) / 0.5
    return Color(red: 0.6 + 0.4 * t, green: 0.2 + 0.1 * t, blue: 0.9 - 0.65 * t)
}

/// 테두리 빛 색 고르기 (0 = 템포에 따라 자동)
enum PacerColors {
    static let options: [(name: String, color: Color?)] = [
        ("자동", nil), ("빨강", Color(hex: 0xEF4444)), ("분홍", Color(hex: 0xEC4899)), ("보라", Color(hex: 0x8B5CF6)),
        ("파랑", Color(hex: 0x3B82F6)), ("청록", Color(hex: 0x06B6D4)), ("초록", Color(hex: 0x22C55E)), ("흰색", .white),
    ]

    static func color(_ index: Int, bpm: Double) -> Color {
        guard options.indices.contains(index), let c = options[index].color else { return pulseColor(bpm) }
        return c
    }
}

/// 영상 위 4면 두꺼운 안쪽 그라데이션 테두리 글로우 (가운데는 가리지 않음, 터치 통과)
struct EdgePulseOverlayView: View {
    let engine: RhythmPacerEngine
    @State private var glow = 0.0

    var body: some View {
        let c = PacerColors.color(engine.colorIndex, bpm: engine.bpm)
        let k = max(0.2, engine.intensity)
        let edgeAlpha = (0.18 + 0.66 * glow) * k
        let stops: [Gradient.Stop] = [
            .init(color: c.opacity(edgeAlpha), location: 0.0),
            .init(color: c.opacity(edgeAlpha * 0.52), location: 0.34),
            .init(color: c.opacity(edgeAlpha * 0.16), location: 0.72),
            .init(color: .clear, location: 1.0),
        ]

        GeometryReader { geo in
            let depth = max(32, min(geo.size.width, geo.size.height) * (0.09 + 0.08 * glow) * (0.55 + 0.45 * k))
            ZStack {
                // 4면 안쪽 그라데이션 비네팅
                VStack(spacing: 0) {
                    LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
                        .frame(height: depth)
                    Spacer(minLength: 0)
                    LinearGradient(stops: stops, startPoint: .bottom, endPoint: .top)
                        .frame(height: depth)
                }
                HStack(spacing: 0) {
                    LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
                        .frame(width: depth)
                    Spacer(minLength: 0)
                    LinearGradient(stops: stops, startPoint: .trailing, endPoint: .leading)
                        .frame(width: depth)
                }

                // 코너를 따라 안쪽으로 자연스럽게 번지는 아우라
                RoundedRectangle(cornerRadius: 48, style: .continuous)
                    .strokeBorder(c.opacity((0.20 + 0.65 * glow) * k),
                                  lineWidth: (12 + 16 * glow) * (0.5 + 0.5 * k))
                    .blur(radius: 10 + 10 * glow)
                    .clipShape(RoundedRectangle(cornerRadius: 48, style: .continuous))

                // 얇은 외곽 액센트 림 하이라이트
                RoundedRectangle(cornerRadius: 48, style: .continuous)
                    .strokeBorder(c.opacity((0.22 + 0.72 * glow) * k),
                                  lineWidth: (2.5 + 3.5 * glow) * (0.5 + 0.5 * k))
                    .blendMode(.plusLighter)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .opacity(engine.edgePulse && engine.running && !engine.inBreak ? 1 : 0)
        .onChange(of: engine.beat) { _, _ in
            glow = 1
            withAnimation(.easeOut(duration: min(0.65, 48 / max(engine.bpm, 1)))) { glow = 0 }
        }
        .accessibilityHidden(true)
    }
}

/// 영상 위에 겹쳐 쓰는 작은 컨트롤 (일시정지 / BPM ±10 / 프리셋)
struct PacerMiniControls: View {
    @Bindable var engine: RhythmPacerEngine
    /// 있으면 메트로놈 메뉴 대신 설정(템포·색·음악 맞춤) 버튼
    var onCustomize: (() -> Void)? = nil

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                Button { engine.toggle() } label: { Image(systemName: engine.running ? "pause.fill" : "play.fill").frame(width: 40, height: 40) }
                    .glassEffect(.regular.interactive(), in: .circle)
                Button { engine.nudge(-10) } label: { Text("−10").font(.caption.weight(.bold)).frame(width: 40, height: 40) }
                    .glassEffect(.regular.interactive(), in: .circle)
                Text(engine.inBreak ? "정지" : "\(Int(engine.bpm))")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 44)
                Button { engine.nudge(10) } label: { Text("+10").font(.caption.weight(.bold)).frame(width: 40, height: 40) }
                    .glassEffect(.regular.interactive(), in: .circle)
                if let open = onCustomize {
                    Button(action: open) { Image(systemName: "slider.horizontal.3").frame(width: 40, height: 40) }
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("페이스 메이커 설정")
                } else {
                    Menu {
                        Picker("프리셋", selection: $engine.preset) {
                            ForEach(RhythmPreset.allCases) { Text(verbatim: $0.title).tag($0) }
                        }
                    } label: { Image(systemName: "metronome").frame(width: 40, height: 40) }
                        .glassEffect(.regular.interactive(), in: .circle)
                }
            }
            .foregroundStyle(.white)
        }
    }
}

// MARK: - 독립 실행 화면

struct RhythmPacerStandaloneView: View {
    @StateObject private var engine: RhythmPacerEngine
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Query private var custom: [RhythmPresetConfig]
    @State private var ring = 1.0
    @State private var pausedByScene = false
    var twistRule: ChallengeTwistRule = .none
    /// 챌린지에서 시작했으면 목표 달성 시 기록
    var onComplete: ((Bool) -> Void)?

    init(preset: RhythmPreset = .gradualBuild, minutes: Int = 8,
         twistRule: ChallengeTwistRule = .none, onComplete: ((Bool) -> Void)? = nil) {
        _engine = StateObject(wrappedValue: RhythmPacerEngine(preset: preset, durationMin: minutes))
        self.twistRule = twistRule
        self.onComplete = onComplete
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            EdgePulseOverlayView(engine: engine)
            VStack(spacing: 24) {
                HStack {
                    Button { close() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("닫기")
                    Spacer()
                    Menu {
                        Picker("프리셋", selection: $engine.preset) {
                            ForEach(RhythmPreset.allCases) { Text($0.title).tag($0) }
                        }
                        if !custom.isEmpty {
                            Section("내 프리셋") {
                                ForEach(custom) { c in Button(c.name) { apply(c) } }
                            }
                        }
                        Divider()
                        Button { saveCustom() } label: { Label("지금 설정을 내 프리셋으로", systemImage: "square.and.arrow.down") }
                    } label: {
                        Label(engine.preset.title, systemImage: "metronome").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).frame(height: 44)
                    }
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
                .foregroundStyle(.white)
                if twistRule != .none {
                    StatusPill(text: "변주: \(twistRule.rawValue)", color: AppTheme.neonAmber, icon: "sparkles")
                }
                if engine.inBreak {
                    CooldownGuideCapsule(remaining: engine.breakRemainingSec, total: 20, breathIn: engine.breathIn)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer()
                ZStack {
                    Circle().stroke(pulseColor(engine.bpm).opacity(0.35), lineWidth: 2).frame(width: 220, height: 220)
                    Circle().fill(pulseColor(engine.bpm).opacity(engine.inBreak ? 0.15 : 0.3))
                        .frame(width: 200, height: 200)
                        .scaleEffect(engine.inBreak ? (engine.breathIn ? 1.0 : 0.6) : ring)
                        .animation(engine.inBreak ? .easeInOut(duration: 4) : nil, value: engine.breathIn)
                    VStack(spacing: 4) {
                        Text(engine.inBreak ? (engine.breathIn ? "들숨" : "날숨") : "\(Int(engine.bpm.rounded()))")
                            .font(.system(size: 52, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(engine.inBreak ? "완전 정지 · 골반 힘 빼기" : "BPM").font(.caption.weight(.medium)).opacity(0.7)
                    }
                    .foregroundStyle(.white)
                }
                Text(engine.finished ? "완주!" : "남은 시간 \(time(engine.remaining))")
                    .font(.headline.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                Text(engine.preset.detail).font(.footnote).foregroundStyle(.white.opacity(0.5)).multilineTextAlignment(.center)
                Spacer()
                HStack(spacing: 14) {
                    toggle("테두리", "rectangle.dashed", $engine.edgePulse)
                    toggle("진동", "iphone.radiowaves.left.and.right", $engine.haptic)
                    toggle("이어폰", "airpodspro", $engine.audio)
                }
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button { engine.nudge(-10) } label: { Text("−10").frame(width: 56, height: 52) }
                            .glassEffect(.regular.interactive(), in: .capsule)
                        Button { engine.toggle() } label: {
                            Label(engine.running ? "일시정지" : (engine.finished ? "다시" : "시작"),
                                  systemImage: engine.running ? "pause.fill" : "play.fill")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .glassEffect(.regular.tint(pulseColor(engine.bpm).opacity(0.6)).interactive(), in: .capsule)
                        Button { engine.nudge(10) } label: { Text("+10").frame(width: 56, height: 52) }
                            .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                }
                if !engine.running && engine.elapsed == 0 {
                    Stepper("길이 \(engine.durationMin)분", value: $engine.durationMin, in: 3...30)
                        .foregroundStyle(.white).padding(.horizontal, 8)
                }
            }
            .padding(20)
            if phase != .active { PrivacyCover() }
        }
        .preferredColorScheme(.dark)
        .onChange(of: engine.beat) { _, _ in
            ring = 1.08
            withAnimation(.easeOut(duration: 0.35)) { ring = 0.92 }
        }
        .onChange(of: engine.finished) { _, f in if f { onComplete?(true) } }
        .onChange(of: phase) { _, p in
            if p != .active {
                if engine.running { pausedByScene = true }
                engine.pause()
            } else if pausedByScene {
                pausedByScene = false
                engine.start()
            }
        }
        .onDisappear { engine.pause(); TrainingCue.stop() }
    }

    private func toggle(_ title: String, _ icon: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Label(title, systemImage: icon).font(.caption.weight(.semibold))
                .padding(.horizontal, 12).frame(height: 36)
        }
        .glassEffect(on.wrappedValue ? .regular.tint(.white.opacity(0.25)).interactive() : .regular.interactive(), in: .capsule)
        .foregroundStyle(on.wrappedValue ? Color.white : Color.white.opacity(0.45))
        .accessibilityValue(on.wrappedValue ? "켬" : "끔")
    }

    private func close() {
        if !engine.finished && engine.elapsed > 30 { onComplete?(false) }
        engine.pause()
        dismiss()
    }

    private func apply(_ c: RhythmPresetConfig) {
        engine.preset = RhythmPreset(rawValue: c.mode) ?? .gradualBuild
        engine.durationMin = c.durationMin
        engine.edgePulse = c.enableEdgePulse
        engine.haptic = c.enableHaptic
        engine.audio = c.enableAudio
    }

    private func saveCustom() {
        let c = RhythmPresetConfig(name: "\(engine.preset.title) \(engine.durationMin)분", mode: engine.preset)
        c.durationMin = engine.durationMin
        c.enableEdgePulse = engine.edgePulse
        c.enableHaptic = engine.haptic
        c.enableAudio = engine.audio
        ctx.insert(c)
        try? ctx.save()
    }

    private func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}
