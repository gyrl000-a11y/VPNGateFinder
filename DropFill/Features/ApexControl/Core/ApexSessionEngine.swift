import Foundation
import Observation
import SwiftUI

/// 허공 제스처·시선·PONR 패드에서 오는 입력
enum ApexInput: Equatable {
    case hold, swipeRight, swipeLeft, gazeLeft, gazeRight, ponr, partnerClimaxDone
}

/// 화면 테두리 경고
enum BezelFlash: Equatable {
    case autoBrake   // 목표보다 25% 넘게 4초 이상 빠름 → 위쪽 크림슨
    case driftFast   // 절정 고정 중 빨라짐 → 위쪽 빨강
    case driftSlow   // 절정 고정 중 느려짐 → 아래쪽 금색
}

/// APEX 세션 진행: 코스 단계 · 규칙 · 끼어들기(정지·방어·절정 고정) · 매트리스 리듬 감시
/// 화면마다 새로 만드는 무거운 객체라 @Observable + ObservableObject (@StateObject로 생성)
@MainActor
@Observable
final class ApexSessionEngine: ObservableObject {
    let mode: ApexMode
    let course: ApexCourse
    let rules: Set<HardcoreRule>
    /// 매트리스 리듬 감시를 켰는지 (AUTO-BRAKE·ZERO-DRIFT)
    let cadenceOn: Bool

    // 화면에 보이는 값 (보이는 단위가 바뀔 때만 씀)
    private(set) var phase: ApexPhase
    private(set) var stepRemaining = 0
    private(set) var elapsed = 0
    private(set) var targetBPM = 0
    private(set) var measuredBPM: Int?
    private(set) var running = false
    private(set) var finished = false
    private(set) var flash: BezelFlash?
    private(set) var flashCount = 0
    private(set) var notice: String?
    private(set) var edges = 0
    private(set) var hardStops = 0
    private(set) var ponrTaps = 0
    private(set) var earlyPonr = 0
    private(set) var autoBrakes = 0
    private(set) var driftCorrections = 0
    private(set) var lockedBPM: Int?
    private(set) var partnerClimaxDone = false
    private(set) var plannedSeconds: Int
    private(set) var isSighStep = false

    /// 120fps 도형 위상 (그리기 쪽에서 매 프레임 읽음, 화면 갱신은 일으키지 않음)
    @ObservationIgnored private(set) var accumulator = MotionGeometryMath.PhaseAccumulator()
    @ObservationIgnored private var queue: [CourseStep]
    @ObservationIgnored private var current: CourseStep
    @ObservationIgnored private var stepStart = 0.0
    @ObservationIgnored private var bpmOffset = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var bpmSum = 0.0
    @ObservationIgnored private var bpmCount = 0.0
    @ObservationIgnored private(set) var peakBPM = 0.0
    @ObservationIgnored private var overSince: Double?
    @ObservationIgnored private var lastDriftFlash = -10.0
    @ObservationIgnored private var falseReleaseUsed = false
    @ObservationIgnored private var climaxStart: Double?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private var origin: ContinuousClock.Instant
    @ObservationIgnored var random: () -> Double = { Double.random(in: 0..<1) }

    init(course: ApexCourse, rules: Set<HardcoreRule>, cadenceOn: Bool) {
        self.mode = course.mode
        self.course = course
        self.rules = rules
        self.cadenceOn = cadenceOn
        self.queue = course.steps
        self.current = course.steps.first ?? CourseStep(.hardStop, 1)
        self.phase = current.phase
        self.plannedSeconds = course.totalSeconds
        self.origin = ContinuousClock.now
    }

    /// 세션 시작 뒤 지난 초 (정밀)
    func now() -> Double {
        let d = clock.now - origin
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    var progress: Double { plannedSeconds > 0 ? min(1, Double(elapsed) / Double(plannedSeconds)) : 0 }
    var averageBPM: Double { bpmCount > 0 ? bpmSum / bpmCount : 0 }
    var releaseOpen: Bool { phase == .releaseUnlocked }
    var currentStep: CourseStep { current }

    // MARK: 진행

    func start() {
        guard !running else { return }
        origin = ContinuousClock.now
        startedAt = Date()
        running = true
        finished = false
        queue = course.steps
        beginNext()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self?.tick()
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        running = false
    }

    func tick() {
        guard running else { return }
        let t = now()
        let e = Int(t)
        if e != elapsed { elapsed = e }
        let remaining = max(0, Int((Double(current.seconds) - (t - stepStart)).rounded(.up)))
        if remaining != stepRemaining { stepRemaining = remaining }
        if targetBPM > 0 && (measuredBPM == nil || !cadenceOn) {
            bpmSum += Double(targetBPM) / 10
            bpmCount += 0.1
        }
        if t - stepStart >= Double(current.seconds) { completeStep() }
    }

    private func completeStep() {
        switch current.phase {
        case .edgeSprint:
            edges += 1
        case .herClimaxLock:
            if let s = climaxStart, now() - s >= 20 { partnerClimaxDone = true }
            climaxStart = nil
            lockedBPM = nil
        case .hardStop, .rescueStaticGrind:
            if rules.contains(.mandatorySigh) && current.sigh != true {
                queue.insert(CourseStep(.hardStop, Int(MotionGeometryMath.sighCycle), sigh: true), at: 0)
            }
        default:
            break
        }
        beginNext()
    }

    private func beginNext() {
        guard !queue.isEmpty else { return finish() }
        var next = queue.removeFirst()

        if next.phase == .releaseUnlocked {
            if rules.contains(.lockoutNEdges) && edges < HardcoreRule.edgesToUnlock {
                queue.insert(next, at: 0)
                queue.insert(contentsOf: [CourseStep(.edgeSprint, 40), CourseStep(.hardStop, 35)], at: 0)
                plannedSeconds += 75
                show("엣지 \(edges)/\(HardcoreRule.edgesToUnlock) · 마무리가 아직 잠겨 있어요")
                return beginNext()
            }
            if mode == .partner && rules.contains(.sheFirstLockout) && !partnerClimaxDone {
                queue.insert(next, at: 0)
                queue.insert(CourseStep(.herClimaxLock, 90), at: 0)
                plannedSeconds += 90
                show("파트너 먼저 · 절정 고정을 먼저 해요")
                return beginNext()
            }
            if rules.contains(.falseRelease) && !falseReleaseUsed {
                falseReleaseUsed = true
                if random() < 0.5 {
                    let rest = next.seconds
                    next = CourseStep(.releaseUnlocked, 20, bpm: next.bpm)
                    queue.insert(contentsOf: [CourseStep(.edgeSprint, 40), CourseStep(.hardStop, 35),
                                              CourseStep(.releaseUnlocked, rest, bpm: next.bpm)], at: 0)
                    plannedSeconds += 95
                    pendingFalseRelease = true
                }
            }
        } else if pendingFalseRelease && current.phase == .releaseUnlocked {
            pendingFalseRelease = false
            show("가짜 해제! 다시 잠겼어요 · 엣지 한 번 더")
        }

        current = next
        stepStart = now()
        stepRemaining = next.seconds
        isSighStep = next.sigh == true
        if phase != next.phase { phase = next.phase }
        if next.phase == .herClimaxLock && climaxStart == nil { climaxStart = stepStart }
        bpmOffset = 0
        applyBPM()
    }
    @ObservationIgnored private var pendingFalseRelease = false

    private func finish() {
        stop()
        finished = true
    }

    private func applyBPM() {
        let base = lockedBPM ?? current.bpm
        let bpm = base == 0 ? 0 : min(200, max(20, base + bpmOffset))
        if bpm != targetBPM { targetBPM = bpm }
        accumulator.setBPM(Double(bpm), at: now())
        peakBPM = max(peakBPM, Double(bpm))
    }

    private func show(_ text: String) {
        notice = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            if self?.notice == text { self?.notice = nil }
        }
    }

    /// 지금 단계를 잠깐 멈추고 끼어들 단계를 먼저 실행 (남은 시간은 뒤로 미룸)
    private func interrupt(_ steps: [CourseStep]) {
        let left = Int(Double(current.seconds) - (now() - stepStart))
        if left > 3 && !current.phase.isStop && current.phase != .herClimaxLock && current.phase != .aftershockGlide {
            queue.insert(CourseStep(current.phase, left, bpm: current.bpm), at: 0)
        }
        queue.insert(contentsOf: steps, at: 0)
        plannedSeconds += steps.reduce(0) { $0 + $1.seconds }
        beginNext()
    }

    // MARK: 입력

    func handle(_ input: ApexInput) {
        guard running else { return }
        switch input {
        case .hold:
            hardStops += 1
            if mode == .solo {
                edges += 1
                interrupt([CourseStep(.hardStop, 30)])
                show("완전 정지 · 길게 내쉬어요")
            } else {
                interrupt([CourseStep(.rescueStaticGrind, 20)])
                show("밀착 방어 20초")
            }
        case .swipeRight:
            if mode == .solo {
                bpmOffset += 15
                applyBPM()
                show("템포 +15")
            } else {
                lockClimax()
            }
        case .swipeLeft:
            if mode == .solo {
                bpmOffset -= 15
                applyBPM()
                show("템포 −15")
            } else {
                aftershock()
            }
        case .gazeLeft:
            hardStops += 1
            interrupt([CourseStep(.rescueStaticGrind, 20)])
            show("시선 · 밀착 방어")
        case .gazeRight:
            lockClimax()
        case .ponr:
            ponrTaps += 1
            hardStops += 1
            if rules.contains(.earlyPonrPenalty) && progress < 0.7 {
                earlyPonr += 1
                interrupt([CourseStep(.hardStop, 60), CourseStep(.reverseKegel, 60)])
                show("이른 PONR · 2분 정지·역케겔 블록")
            } else {
                edges += 1
                interrupt([CourseStep(.hardStop, 30), CourseStep(.reverseKegel, 20)])
                show("PONR · 정지하고 힘 풀기")
            }
        case .partnerClimaxDone:
            partnerClimaxDone = true
            if current.phase == .herClimaxLock { aftershock() }
        }
    }

    /// 파트너 절정 고정: 지금 실제 속도(매트리스 측정)를 그대로 고정
    private func lockClimax() {
        guard current.phase != .herClimaxLock else { return }
        let bpm = measuredBPM ?? targetBPM
        lockedBPM = max(30, bpm == 0 ? ApexPhase.herClimaxLock.defaultBPM : bpm)
        interrupt([CourseStep(.herClimaxLock, 120, bpm: lockedBPM)])
        show("절정 고정 · \(lockedBPM ?? 0) BPM 유지")
    }

    /// 절정 직후 과민기 보호 → 여운 글라이드 (45~60초)
    private func aftershock() {
        if current.phase == .herClimaxLock, let s = climaxStart, now() - s >= 20 { partnerClimaxDone = true }
        climaxStart = nil
        lockedBPM = nil
        interrupt([CourseStep(.aftershockGlide, 50)])
        show("여운 글라이드 · 아주 부드럽게")
    }

    // MARK: 매트리스 리듬

    func cadence(_ bpm: Double?) {
        guard running, cadenceOn else { return }
        guard let bpm else { if measuredBPM != nil { measuredBPM = nil }; return }
        let rounded = Int(bpm.rounded())
        if measuredBPM != rounded { measuredBPM = rounded }
        bpmSum += bpm * 0.5
        bpmCount += 0.5
        peakBPM = max(peakBPM, bpm)
        let t = now()

        // ZERO-DRIFT: 절정 고정 중 ±8% 넘으면 방향 알림
        if phase == .herClimaxLock, rules.contains(.zeroDriftLock), let lock = lockedBPM ?? (targetBPM > 0 ? targetBPM : nil) {
            let dev = (bpm - Double(lock)) / Double(lock)
            if abs(dev) > 0.08 && t - lastDriftFlash > 1.5 {
                lastDriftFlash = t
                driftCorrections += 1
                pulse(dev > 0 ? .driftFast : .driftSlow)
            }
            return
        }
        // AUTO-BRAKE: 목표보다 25% 넘게 4초 이상 빠르면
        guard targetBPM > 0, !phase.isStop else { overSince = nil; return }
        if bpm > Double(targetBPM) * 1.25 {
            if let s = overSince {
                if t - s > 4 {
                    overSince = nil
                    autoBrakes += 1
                    pulse(.autoBrake)
                    show("AUTO-BRAKE · 너무 빨라요")
                }
            } else {
                overSince = t
            }
        } else {
            overSince = nil
        }
    }

    private func pulse(_ f: BezelFlash) {
        flash = f
        flashCount += 1
        let n = flashCount
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            if self?.flashCount == n { self?.flash = nil }
        }
    }

    // MARK: 기록

    func record(released: Bool, note: String) -> TrainingSessionRecord {
        let r = TrainingSessionRecord()
        r.startedAt = startedAt
        r.durationSec = Double(elapsed)
        r.mode = mode.rawValue
        r.courseID = course.id
        r.courseTitle = course.title
        r.hardStops = hardStops
        r.edges = edges
        r.ponrTaps = ponrTaps
        r.earlyPonr = earlyPonr
        r.autoBrakes = autoBrakes
        r.driftCorrections = driftCorrections
        r.avgBPM = averageBPM
        r.peakBPM = peakBPM
        r.finished = finished
        r.released = released
        r.rulesRaw = rules.map(\.rawValue).sorted()
        r.note = note
        return r
    }
}
