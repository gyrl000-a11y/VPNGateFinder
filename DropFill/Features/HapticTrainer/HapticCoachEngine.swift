import AVFoundation
import CoreHaptics
import UIKit

/// 햅틱 엔진 복구 상태 머신 (순수 계산, 단위 테스트용)
enum HapticRecoveryPolicy {
    struct State: Equatable {
        var engineCreated = false
        var engineRunning = false
        var needsRecreate = false
        var activeLoopCount = 0
    }

    enum Event: Equatable {
        case ensure
        case stopped
        case reset
        case interruptionBegan
        case interruptionEnded
        case becameActive
        case audioSessionChanged
    }

    struct Action: Equatable {
        var recreate: Bool
        var start: Bool
        var notifyLoops: Bool
    }

    nonisolated static func reduce(state: inout State, event: Event) -> Action {
        switch event {
        case .ensure:
            if !state.engineCreated || state.needsRecreate {
                state.engineCreated = true
                state.needsRecreate = false
                state.engineRunning = true
                return Action(recreate: true, start: true, notifyLoops: false)
            }
            if !state.engineRunning {
                state.engineRunning = true
                return Action(recreate: false, start: true, notifyLoops: false)
            }
            return Action(recreate: false, start: false, notifyLoops: false)

        case .stopped:
            state.engineRunning = false
            return Action(recreate: false, start: false, notifyLoops: false)

        case .reset:
            state.engineRunning = false
            state.needsRecreate = true
            return Action(recreate: false, start: false, notifyLoops: false)

        case .interruptionBegan:
            state.engineRunning = false
            return Action(recreate: false, start: false, notifyLoops: false)

        case .interruptionEnded, .becameActive, .audioSessionChanged:
            guard state.engineCreated || state.activeLoopCount > 0 else {
                return Action(recreate: false, start: false, notifyLoops: false)
            }
            let recreate = !state.engineCreated || state.needsRecreate
            state.engineCreated = true
            state.needsRecreate = false
            state.engineRunning = true
            return Action(recreate: recreate, start: true, notifyLoops: state.activeLoopCount > 0)
        }
    }
}

/// CoreHaptics 파형: 지근 수축(서서히 조임), 속근 단발, 완전 이완, 역케겔 호흡 웨이브, 리듬 비트
@MainActor
final class HapticCoachEngine {
    static let shared = HapticCoachEngine()

    var intensityScale = 1.0
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private let fallback = UIImpactFeedbackGenerator(style: .soft)
    let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    private var isEngineRunning = false
    private var needsRecreate = false
    private var isRecovering = false
    private var lastForegroundRecovery: Date = .distantPast
    private var recoveryHooks: [UUID: @MainActor () -> Void] = [:]
    private var observers: [NSObjectProtocol] = []

    private init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleForegroundRecovery() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            Task { @MainActor in
                if type == .began {
                    self?.isEngineRunning = false
                } else if type == .ended {
                    self?.handleAudioSessionRecovery()
                }
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.engine = nil
                self?.isEngineRunning = false
                self?.needsRecreate = true
                self?.handleAudioSessionRecovery()
            }
        })
    }

    @discardableResult
    func registerRecoveryHook(_ hook: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        recoveryHooks[id] = hook
        return id
    }

    func unregisterRecoveryHook(_ id: UUID?) {
        guard let id else { return }
        recoveryHooks.removeValue(forKey: id)
    }

    private func notifyRecoveryHooks() {
        for hook in recoveryHooks.values { hook() }
    }

    /// 엔진이 없거나 멈췄으면 즉시 생성·시작 (isAutoShutdownEnabled = false)
    @discardableResult
    func ensureRunning() -> CHHapticEngine? {
        guard supported else { return nil }
        if needsRecreate {
            engine = nil
            isEngineRunning = false
            needsRecreate = false
        }
        if let e = engine {
            if !isEngineRunning {
                do {
                    try e.start()
                    isEngineRunning = true
                } catch {
                    engine = nil
                    isEngineRunning = false
                    return createAndStartEngine()
                }
            }
            return e
        }
        return createAndStartEngine()
    }

    private func createAndStartEngine() -> CHHapticEngine? {
        do {
            let e = try CHHapticEngine()
            e.playsHapticsOnly = true
            e.isAutoShutdownEnabled = false
            e.resetHandler = { [weak self] in
                Task { @MainActor in
                    self?.isEngineRunning = false
                    self?.needsRecreate = false
                    _ = self?.ensureRunning()
                    self?.notifyRecoveryHooks()
                }
            }
            e.stoppedHandler = { [weak self] _ in
                Task { @MainActor in
                    self?.isEngineRunning = false
                }
            }
            try e.start()
            engine = e
            isEngineRunning = true
            return e
        } catch {
            engine = nil
            isEngineRunning = false
            return nil
        }
    }

    /// scenePhase == .active 복귀 시 엔진 및 진행 중인 루프 복구 (0.35초 디바운스)
    func handleForegroundRecovery() {
        guard supported, !isRecovering, (engine != nil || !recoveryHooks.isEmpty) else { return }
        let now = Date()
        guard now.timeIntervalSince(lastForegroundRecovery) >= 0.35 else { return }
        lastForegroundRecovery = now
        isRecovering = true
        defer { isRecovering = false }
        isEngineRunning = false
        _ = ensureRunning()
        notifyRecoveryHooks()
    }

    /// 오디오 세션 변경/인터럽션 종료 직후 엔진 재기동 및 루프 복구
    func recoverAfterAudioSessionChange(notifyLoops: Bool = true) {
        guard supported, !isRecovering, (engine != nil || !recoveryHooks.isEmpty) else { return }
        isRecovering = true
        defer { isRecovering = false }
        isEngineRunning = false
        _ = ensureRunning()
        if notifyLoops { notifyRecoveryHooks() }
    }

    func handleAudioSessionRecovery() {
        recoverAfterAudioSessionChange()
    }

    private func scaled(_ v: Double) -> Float { Float(min(1, max(0, v * intensityScale))) }

    private func play(_ events: [CHHapticEvent], curves: [CHHapticParameterCurve] = []) {
        guard let e = ensureRunning() else {
            fallback.impactOccurred(intensity: CGFloat(min(1, 0.6 * intensityScale)))
            return
        }
        do {
            try player?.stop(atTime: CHHapticTimeImmediate)
            let p = try e.makeAdvancedPlayer(with: CHHapticPattern(events: events, parameterCurves: curves))
            try p.start(atTime: CHHapticTimeImmediate)
            player = p
        } catch {
            // 실패 시 1회 엔진 재생성 후 재시도
            engine = nil
            isEngineRunning = false
            needsRecreate = true
            if let retryEngine = ensureRunning() {
                do {
                    let p = try retryEngine.makeAdvancedPlayer(with: CHHapticPattern(events: events, parameterCurves: curves))
                    try p.start(atTime: CHHapticTimeImmediate)
                    player = p
                    return
                } catch {}
            }
            fallback.impactOccurred(intensity: CGFloat(min(1, 0.6 * intensityScale)))
        }
    }

    func stop() { try? player?.stop(atTime: CHHapticTimeImmediate) }

    private func continuous(_ i: Double, _ s: Double, at t: Double = 0, dur: Double) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous,
                      parameters: [.init(parameterID: .hapticIntensity, value: scaled(i)),
                                   .init(parameterID: .hapticSharpness, value: Float(s))],
                      relativeTime: t, duration: dur)
    }

    private func transient(_ i: Double, _ s: Double, at t: Double) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient,
                      parameters: [.init(parameterID: .hapticIntensity, value: scaled(i)),
                                   .init(parameterID: .hapticSharpness, value: Float(s))],
                      relativeTime: t)
    }

    /// 지근 수축: 0.3 → 0.85 램프 후 유지 + 1초마다 미세 틱
    func contract(_ seconds: Double) {
        var ev = [continuous(1.0, 0.65, dur: seconds)]
        var t = 1.0
        while t < seconds { ev.append(transient(0.4, 0.5, at: t)); t += 1 }
        let ramp = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
            .init(relativeTime: 0, value: 0.3), .init(relativeTime: min(1, seconds), value: 0.85),
            .init(relativeTime: seconds, value: 0.85),
        ], relativeTime: 0)
        play(ev, curves: [ramp])
    }

    /// 속근 단발: 0.15초 강하고 또렷하게
    func flick() { play([continuous(1.0, 0.95, dur: 0.15)]) }

    /// 완전 이완: 시작과 끝만 아주 약하게
    func rest(_ seconds: Double) {
        play([transient(0.25, 0.2, at: 0), transient(0.25, 0.2, at: max(0.1, seconds - 0.1))])
    }

    /// 역케겔 호흡: 0.45 → 0.10 느리고 묵직한 웨이브
    func breath(_ seconds: Double, inhale: Bool) {
        let curve = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
            .init(relativeTime: 0, value: inhale ? 0.45 : 0.25),
            .init(relativeTime: seconds * 0.5, value: inhale ? 0.3 : 0.15),
            .init(relativeTime: seconds, value: 0.10),
        ], relativeTime: 0)
        play([continuous(1.0, 0.12, dur: seconds)], curves: [curve])
    }

    /// 리듬 비트 (BPM이 높을수록 세게)
    func beat(strength: Double) {
        play([transient(0.35 + 0.6 * strength, 0.4 + 0.4 * strength, at: 0)])
    }

    /// '괄약근 힘 빼기' 리마인드: 아주 약한 이완 파동 1회
    func relaxReminder() {
        let curve = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
            .init(relativeTime: 0, value: 0.0), .init(relativeTime: 0.6, value: 0.3), .init(relativeTime: 1.4, value: 0.0),
        ], relativeTime: 0)
        play([continuous(1.0, 0.1, dur: 1.4)], curves: [curve])
    }
}

/// 이어폰 전용 저음 리듬 톤. 오디오 파일 없이 AVAudioSourceNode로 사인파를 실시간 합성
@MainActor
final class AudioPulseCoach {
    static let shared = AudioPulseCoach()

    enum Mode: String, CaseIterable { case off, audioOnly, both
        var title: String { self == .off ? "햅틱만" : self == .audioOnly ? "소리만" : "소리 + 햅틱" }
    }

    /// 렌더 스레드와 같이 쓰는 톤 상태 (짧은 값 쓰기라 잠금 없이 씀)
    final class Tone: @unchecked Sendable {
        var f0 = 200.0, f1 = 200.0
        var total = 0, elapsed = 0
        var attack = 0, release = 0
        var gain: Float = 0.6
        var phase = 0.0
        var active = false
    }

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let tone = Tone()
    private var started = false
    private var interruptionObserver: NSObjectProtocol?
    var volume: Float = 0.6 { didSet { tone.gain = volume } }
    /// 톤 엔진이 돌고 있는지 (이때는 오디오 세션을 끄지 않음)
    var isRunning: Bool { started && engine.isRunning }

    private init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            Task { @MainActor in
                guard let self, type == .ended, self.started, !self.engine.isRunning else { return }
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, options: [.mixWithOthers])
                try? session.setActive(true)
                try? self.engine.start()
            }
        }
    }

    /// 블루투스·유선 이어폰이 연결돼 있는지 (스피커면 소리를 내지 않음)
    var headphonesConnected: Bool {
        let ports: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .headphones, .usbAudio]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { ports.contains($0.portType) }
    }

    private func start() -> Bool {
        if started { return true }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        let fmt = engine.outputNode.inputFormat(forBus: 0)
        let sr = fmt.sampleRate > 0 ? fmt.sampleRate : 44_100
        let node = Self.makeNode(tone, sampleRate: sr)
        let mono = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: mono)
        do {
            try engine.start()
            source = node
            started = true
            sampleRate = sr
            HapticCoachEngine.shared.recoverAfterAudioSessionChange(notifyLoops: false)
        } catch {
            return false
        }
        return true
    }

    /// 렌더 블록은 오디오 스레드에서 불리므로 메인 액터와 무관한 곳에서 만든다
    nonisolated private static func makeNode(_ t: Tone, sampleRate sr: Double) -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, frameCount, ablPointer -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(ablPointer)
            for frame in 0..<Int(frameCount) {
                var sample: Float = 0
                if t.active && t.elapsed < t.total {
                    let p = Double(t.elapsed) / Double(max(1, t.total))
                    let f = t.f0 + (t.f1 - t.f0) * p
                    // 클릭 소리 방지용 페이드 인·아웃
                    var env = 1.0
                    if t.elapsed < t.attack { env = Double(t.elapsed) / Double(max(1, t.attack)) }
                    let remain = t.total - t.elapsed
                    if remain < t.release { env = min(env, Double(remain) / Double(max(1, t.release))) }
                    sample = Float(sin(t.phase) * env) * t.gain * 0.5
                    t.phase += 2 * .pi * f / sr
                    if t.phase > 2 * .pi { t.phase -= 2 * .pi }
                    t.elapsed += 1
                } else {
                    t.active = false
                }
                for b in abl {
                    b.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
                }
            }
            return noErr
        }
    }

    private var sampleRate = 44_100.0

    func play(from f0: Double, to f1: Double, seconds: Double, attack: Double = 0.08, release: Double = 0.12) {
        guard headphonesConnected, start() else { return }
        tone.f0 = f0; tone.f1 = f1
        tone.total = Int(seconds * sampleRate)
        tone.attack = Int(min(seconds / 2, attack) * sampleRate)
        tone.release = Int(min(seconds / 2, release) * sampleRate)
        tone.gain = volume
        tone.elapsed = 0
        tone.active = true
    }

    func stop() {
        tone.active = false
        if started { engine.stop(); started = false }
        if let s = source { engine.detach(s); source = nil }
    }
}

/// 햅틱 + 이어폰 소리를 설정에 맞춰 함께 내는 창구
@MainActor
enum TrainingCue {
    static var mode: AudioPulseCoach.Mode = .both

    private static var audio: Bool { mode != .off && AudioPulseCoach.shared.headphonesConnected }
    /// 소리만 모드라도 이어폰이 없으면 햅틱으로 대신
    private static var haptic: Bool { mode != .audioOnly || !AudioPulseCoach.shared.headphonesConnected }

    static func apply(_ s: TrainerSettings?) {
        guard let s else { return }
        mode = AudioPulseCoach.Mode(rawValue: s.audioPulseMode) ?? .both
        AudioPulseCoach.shared.volume = s.audioPulseVolume
        HapticCoachEngine.shared.intensityScale = s.hapticIntensityScale
    }

    static func step(_ st: PFMTProgram.Step) {
        switch st.kind {
        case .contract:
            if haptic { HapticCoachEngine.shared.contract(st.seconds) }
            if audio { AudioPulseCoach.shared.play(from: 170, to: 200, seconds: st.seconds, attack: 0.6) }
        case .flick:
            if haptic { HapticCoachEngine.shared.flick() }
            if audio { AudioPulseCoach.shared.play(from: 260, to: 260, seconds: 0.15, attack: 0.02, release: 0.04) }
        case .rest:
            if haptic { HapticCoachEngine.shared.rest(st.seconds) }
        case .inhale, .hold, .exhale:
            breath(st.seconds, inhale: st.kind != .exhale)
        }
    }

    static func breath(_ seconds: Double, inhale: Bool) {
        if haptic { HapticCoachEngine.shared.breath(seconds, inhale: inhale) }
        if audio {
            AudioPulseCoach.shared.play(from: inhale ? 130 : 120, to: inhale ? 120 : 110, seconds: seconds,
                                        attack: 0.8, release: 0.8)
        }
    }

    static func beat(bpm: Double) {
        let strength = min(1, max(0, (bpm - 55) / 80))
        if haptic { HapticCoachEngine.shared.beat(strength: strength) }
        if audio { AudioPulseCoach.shared.play(from: 110 + 40 * strength, to: 110 + 40 * strength, seconds: 0.12, attack: 0.01, release: 0.06) }
    }

    static func relaxReminder() {
        if haptic { HapticCoachEngine.shared.relaxReminder() }
        if audio { AudioPulseCoach.shared.play(from: 115, to: 110, seconds: 1.2, attack: 0.4, release: 0.6) }
    }

    static func stop() {
        HapticCoachEngine.shared.stop()
        AudioPulseCoach.shared.stop()
    }
}
