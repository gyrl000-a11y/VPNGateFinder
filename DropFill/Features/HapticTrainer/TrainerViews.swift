import Observation
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

// MARK: - 대시보드

struct TrainerDashboardView: View {
    @Environment(\.modelContext) private var ctx
    @Query private var settingsRows: [TrainerSettings]
    @Query(sort: \PFMTSessionLog.date, order: .reverse) private var kegelLogs: [PFMTSessionLog]
    @Query(sort: \EdgingSessionLog.date, order: .reverse) private var edgeLogs: [EdgingSessionLog]
    @State private var runningKegel = false
    @State private var runningEdge = false
    @State private var showSettings = false

    private var settings: TrainerSettings? { settingsRows.first }
    private var todayKegel: Int {
        kegelLogs.filter { $0.completed && Calendar.current.isDateInToday($0.date) }.count
    }
    private var nonReleaseEdgeLogs: [EdgingSessionLog] {
        edgeLogs.filter { !$0.finishedWithRelease }
    }
    private var todayNonReleaseCount: Int {
        nonReleaseEdgeLogs.filter { Calendar.current.isDateInToday($0.date) }.count
    }

    var body: some View {
        let week = settings?.week ?? 1
        let plan = PFMTProgram.plan(week: week)
        let l = PFMTProgram.level(week: week)
        let edgeAdvisories = EdgingAdvisor.advisories(todayNonReleaseCount: todayNonReleaseCount, elapsedSec: 0, startDate: Date())
        let trendPoints = nonReleaseEdgeLogs.prefix(8).map {
            EdgingAdvisor.TrendPoint(id: $0.id, date: $0.date, durationSec: $0.totalDurationSec,
                                     stops: $0.stopCycleCount, firstThresholdSec: $0.firstThresholdSec)
        }
        let trendSummary = EdgingAdvisor.summarizeTrend(trendPoints)
        OLEDScroll {
            TrainerGuideCard()

            BentoCard(accent: AppTheme.neonCyan) {
                SectionHeaderRow(title: "케겔 + 역케겔 루틴", term: "케겔") {
                    StatusPill(text: "오늘 \(todayKegel)/3", color: AppTheme.neonCyan)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(week)주차").font(AppTheme.metric).foregroundStyle(AppTheme.neonCyan)
                    Text(verbatim: PFMTProgram.stageName(week: week)).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                ValueRow(title: "지근 (천천히 조이기)", value: "\(Int(l.slowContract))초 / \(Int(l.slowRest))초 × \(l.slowReps)",
                         caption: "오래 버티는 힘. 조이고 같은 시간만큼 완전히 풀어요.")
                Hairline()
                ValueRow(title: "속근 (빠르게 조이기)", value: "1초 / \(Int(l.fastRest))초 × \(l.fastReps)",
                         caption: "순간 조절력. 짧게 꽉 조였다 바로 풀어요.")
                Hairline()
                ValueRow(title: "역케겔 (힘 빼기)",
                         value: "\(Int(l.inhale))초\(l.hold > 0 ? "+\(Int(l.hold))초" : "") / \(Int(l.exhale))초 × \(l.reverseReps)",
                         caption: "들숨에 골반을 아래로 툭 풀고 날숨에 편안히 둬요.")
                MicroCaption("약 \(Int(PFMTProgram.totalSeconds(plan) / 60) + 1)분 · 화면을 보지 않고 진동·이어폰 저음만 따라 하면 돼요. 마지막 역케겔 쿨다운은 건너뛸 수 없어요.")
            }

            BentoCard(accent: AppTheme.neonViolet) {
                SectionHeaderRow(title: "엣징 트레이너 (5+1)", term: "엣징") {
                    StatusPill(text: "쿨다운 \(settings?.cooldownSec ?? 25)초", color: AppTheme.neonViolet)
                }
                Text(verbatim: "스톱-스타트 \(settings?.edgingStage ?? 1)단계").font(AppTheme.metricSmall)
                    .foregroundStyle(AppTheme.neonViolet)
                MicroCaption(stageText(settings?.edgingStage ?? 1))
                MicroCaption("흥분 7–8/10에서 멈추고 괄약근을 풀며 숨 쉬기를 5번 반복한 뒤 6번째에 마무리해요. 10–15분을 3번 연속 채우면 다음 단계로 올라가요.")
                ForEach(edgeAdvisories) { adv in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: adv.kind == .congestion ? "exclamationmark.triangle.fill" : "moon.stars.fill")
                            .foregroundStyle(AppTheme.neonAmber)
                            .font(.system(size: 13))
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: adv.title).font(.system(size: 13, weight: .bold)).foregroundStyle(AppTheme.neonAmber)
                            MicroCaption(adv.message)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.neonAmber.opacity(0.12), in: .rect(cornerRadius: 12))
                }
            }

            if !trendPoints.isEmpty {
                BentoCard(accent: AppTheme.neonCyan) {
                    SectionHeaderRow(title: "비사정 엣징 추이") {
                        StatusPill(text: "최근 \(trendSummary.count)회", color: AppTheme.neonCyan)
                    }
                    HStack(spacing: 8) {
                        trendMetric("평균 버틴 시간", formatMinutesSec(trendSummary.avgDurationSec), AppTheme.neonCyan)
                        trendMetric("평균 스톱", String(format: "%.1f회", trendSummary.avgStops), AppTheme.neonViolet)
                        trendMetric("첫 임계점", trendSummary.avgFirstThresholdSec.map(formatMinutesSec) ?? "–", AppTheme.neonAmber)
                    }
                    Hairline()
                    ForEach(trendPoints.prefix(5)) { p in
                        HStack {
                            Text(verbatim: p.date.formatted(.dateTime.month().day().locale(Locale(identifier: "ko_KR"))))
                                .font(AppTheme.caption).foregroundStyle(AppTheme.textSecondary)
                            Spacer()
                            Text(verbatim: "버팀 \(formatMinutesSec(p.durationSec)) · 스톱 \(p.stops)회"
                                 + (p.firstThresholdSec.map { " · 첫 임계 \(formatMinutesSec($0))" } ?? ""))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(AppTheme.textPrimary)
                        }
                    }
                }
            }

            if !kegelLogs.isEmpty || !edgeLogs.isEmpty {
                BentoCard {
                    SectionHeaderRow("최근 기록")
                    ForEach(recentRows) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: row.text).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                            MicroCaption(row.sub)
                        }
                    }
                }
            }

            MicroCaption("참고한 연구: Pastore 2014(골반저근 재활과 사정 지연), Dorey 2005(발기 기능), 2023 스톱-스타트+괄약근 이완 비교 임상(PMC10414676), Milios 2020. 통증이나 배뇨 문제가 있으면 비뇨의학과 상담을 먼저 받으세요.",
                         color: AppTheme.textTertiary)
        }
        .navigationTitle("트레이너")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("트레이너 설정")
            }
        }
        .safeAreaBar(edge: .bottom) {
            HStack(spacing: 10) {
                PrimaryActionButton(title: "케겔 시작", icon: "waveform.path", color: AppTheme.neonCyan) { runningKegel = true }
                PrimaryActionButton(title: "엣징 시작", icon: "timer", color: AppTheme.neonViolet, filled: false) { runningEdge = true }
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
        .fullScreenCover(isPresented: $runningKegel) { KegelSessionView(week: week) }
        .fullScreenCover(isPresented: $runningEdge) {
            EdgingPacerView(stage: settings?.edgingStage ?? 1, cooldown: settings?.cooldownSec ?? 25)
        }
        .sheet(isPresented: $showSettings) { if let s = settings { TrainerSettingsSheet(settings: s) } }
        .onAppear {
            if settingsRows.isEmpty { ctx.insert(TrainerSettings()); try? ctx.save() }
            TrainingCue.apply(settings)
        }
    }

    private func trendMetric(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: value).font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.75)
            Text(verbatim: title).font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 10))
    }

    private func formatMinutesSec(_ sec: Double) -> String {
        let t = max(0, Int(sec.rounded()))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    private func stageText(_ s: Int) -> String {
        switch s {
        case 1: return "영상 없이 몸의 감각과 괄약근 이완 유지에 집중"
        case 2: return "보관함 플레이어의 ‘엣징 스톱’으로 영상과 함께 연습"
        default: return "하이라이트 릴(고자극 구간 연속) 상태에서 10분 이상 조절"
        }
    }

    private struct LogRow: Identifiable { let id: String; let text: String; let sub: String }

    private var recentRows: [LogRow] {
        let f = Date.FormatStyle.dateTime.month().day().hour().minute().locale(Locale(identifier: "ko_KR"))
        let k = kegelLogs.prefix(5).map { l in
            LogRow(id: l.id.uuidString, text: "케겔 \(l.programWeek)주차 " + (l.completed ? "완료" : "중단"),
                   sub: "\(l.date.formatted(f)) · 지근 \(l.slowReps) · 속근 \(l.fastReps) · 역케겔 \(l.reverseReps)")
        }
        let e = edgeLogs.prefix(5).map { l in
            LogRow(id: l.id.uuidString, text: "엣징 \(l.stage)단계 · \(Int(l.totalDurationSec / 60))분 · 스톱 \(l.stopCycleCount)회",
                   sub: "\(l.date.formatted(f)) · " + (l.finishedWithRelease ? "마무리" : "비사정 종료")
                       + (l.firstThresholdSec.map { " · 첫 임계 \(formatMinutesSec($0))" } ?? "")
                       + (l.relaxationScore > 0 ? " · 이완 \(l.relaxationScore)/5" : ""))
        }
        return Array(k + e)
    }
}

// MARK: - 케겔 세션

@MainActor
@Observable
final class KegelRunner: ObservableObject {
    let steps: [PFMTProgram.Step]
    let week: Int
    private(set) var index = 0
    private(set) var left = 0.0
    private(set) var running = false
    private(set) var finished = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var recoveryHookID: UUID?

    init(week: Int) {
        self.week = week
        steps = PFMTProgram.plan(week: week)
    }

    var current: PFMTProgram.Step? { steps.indices.contains(index) ? steps[index] : nil }
    var inCooldown: Bool { current?.block == .reverse }
    var progress: Double {
        let total = PFMTProgram.totalSeconds(steps)
        let done = PFMTProgram.totalSeconds(Array(steps.prefix(index))) + ((current?.seconds ?? 0) - left)
        return total > 0 ? done / total : 0
    }

    func start() {
        guard !running, !finished else { return }
        running = true
        _ = HapticCoachEngine.shared.ensureRunning()
        if recoveryHookID == nil {
            recoveryHookID = HapticCoachEngine.shared.registerRecoveryHook { [weak self] in
                guard let self, self.running, let st = self.current else { return }
                _ = HapticCoachEngine.shared.ensureRunning()
                if self.left > 0.5 { TrainingCue.step(st) }
            }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            while let self, self.running, let st = self.current {
                if self.left <= 0 { self.left = st.seconds; TrainingCue.step(st) }
                try? await Task.sleep(for: .milliseconds(100))
                guard self.running else { break }
                self.left -= 0.1
                if self.left <= 0.0001 {
                    self.left = 0
                    self.index += 1
                    if self.current == nil { self.finish() }
                }
            }
        }
    }

    func pause() {
        running = false
        task?.cancel()
        HapticCoachEngine.shared.unregisterRecoveryHook(recoveryHookID)
        recoveryHookID = nil
        TrainingCue.stop()
    }

    /// 중간에 끝낼 때도 역케겔 쿨다운으로 건너뛰어 근육이 굳지 않게
    func jumpToCooldown() {
        guard let i = steps.firstIndex(where: { $0.block == .reverse }), index < i else { return }
        index = i
        left = 0
    }

    func finish() {
        running = false
        finished = true
        task?.cancel()
        HapticCoachEngine.shared.unregisterRecoveryHook(recoveryHookID)
        recoveryHookID = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func reps(_ b: PFMTProgram.Block) -> Int {
        let done = steps.prefix(index).filter { $0.block == b && ($0.kind == .contract || $0.kind == .flick || $0.kind == .exhale) }
        return done.count
    }

    func tearDown() {
        pause()
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

struct KegelSessionView: View {
    @StateObject private var r: KegelRunner
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var saved = false

    init(week: Int) { _r = StateObject(wrappedValue: KegelRunner(week: week)) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 28) {
                HStack {
                    Button { close() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("끝내기")
                    Spacer()
                    Text("\(r.week)주차 · \(r.current?.block.rawValue ?? "완료")")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                if r.finished {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle").font(.system(size: 54)).foregroundStyle(.green)
                        Text("오늘 루틴 완료").font(.title2.weight(.semibold)).foregroundStyle(.white)
                    }
                } else if let st = r.current {
                    VStack(spacing: 14) {
                        Text(st.title).font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                        Text(String(format: "%.0f", max(0, r.left.rounded(.up))))
                            .font(.system(size: 72, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.9))
                            .contentTransition(.numericText())
                        Text("\(st.rep) / \(st.reps)").font(.headline.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                    }
                }
                Spacer()
                ProgressView(value: r.progress).tint(.white)
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        if r.finished {
                            Button { close() } label: { Text("닫기").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
                        } else {
                            Button { r.running ? r.pause() : r.start() } label: {
                                Label(r.running ? "일시정지" : (r.progress > 0 ? "계속" : "시작"),
                                      systemImage: r.running ? "pause.fill" : "play.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                            if !r.inCooldown {
                                Button { r.jumpToCooldown(); if !r.running { r.start() } } label: {
                                    Text("쿨다운 하고 끝내기").frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.glass)
                            }
                        }
                    }
                    .controlSize(.large)
                }
            }
            .padding(20)
        }
        .preferredColorScheme(.dark)
        .onChange(of: r.finished) { _, f in if f { save(completed: true) } }
        .onChange(of: phase) { _, p in if p != .active { r.pause() } }
        .onDisappear { r.tearDown() }
    }

    private func close() {
        if !r.finished && r.progress > 0 { save(completed: false) }
        r.tearDown()
        dismiss()
    }

    private func save(completed: Bool) {
        guard !saved else { return }
        saved = true
        let log = PFMTSessionLog(programWeek: r.week)
        log.slowReps = r.reps(.slow)
        log.fastReps = r.reps(.fast)
        log.reverseReps = r.reps(.reverse)
        log.completed = completed
        ctx.insert(log)
        try? ctx.save()
    }
}

// MARK: - 엣징 페이서 (임상 5+1 스톱-스타트 + 괄약근 이완)

@MainActor
@Observable
final class EdgingRunner: ObservableObject {
    let stage: Int
    let cooldown: Int
    let startedAt = Date()
    private(set) var elapsed = 0
    private(set) var stops = 0
    private(set) var firstThresholdSec: Int? = nil
    private(set) var coolLeft: Int?
    private(set) var postCoolLeft: Int? = nil
    private(set) var breathIn = true
    private(set) var started = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var postTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryHookID: UUID?

    init(stage: Int, cooldown: Int) {
        self.stage = stage
        self.cooldown = cooldown
    }

    var readyToFinish: Bool { stops >= 5 }

    func start() {
        guard !started else { return }
        started = true
        _ = HapticCoachEngine.shared.ensureRunning()
        if recoveryHookID == nil {
            recoveryHookID = HapticCoachEngine.shared.registerRecoveryHook { [weak self] in
                guard let self else { return }
                _ = HapticCoachEngine.shared.ensureRunning()
                if self.coolLeft != nil || self.postCoolLeft != nil {
                    TrainingCue.breath(4, inhale: self.breathIn)
                }
            }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self.elapsed += 1
                if let c = self.coolLeft {
                    let n = c - 1
                    let into = self.cooldown - n
                    if into % 4 == 0 { self.breathIn.toggle(); TrainingCue.breath(4, inhale: self.breathIn) }
                    self.coolLeft = n > 0 ? n : nil
                } else if self.elapsed % 30 == 0 {
                    TrainingCue.relaxReminder()     // 30초마다 '괄약근 힘 빼기'
                }
            }
        }
    }

    /// 임계점 직전: 멈추고 역케겔 호흡 쿨다운
    func stop() {
        guard started, coolLeft == nil, postCoolLeft == nil else { return }
        stops += 1
        if firstThresholdSec == nil { firstThresholdSec = elapsed }
        coolLeft = cooldown
        breathIn = true
        TrainingCue.breath(4, inhale: true)
    }

    func resumeNow() { coolLeft = nil }

    /// 비사정 종료 후 2분(120초) 역케겔·복식호흡 쿨다운 시작 (원탭 스킵 가능)
    func startPostCooldown(seconds: Int = 120, onFinished: @escaping () -> Void) {
        task?.cancel()
        coolLeft = nil
        postTask?.cancel()
        postCoolLeft = seconds
        breathIn = true
        _ = HapticCoachEngine.shared.ensureRunning()
        TrainingCue.breath(4, inhale: true)
        postTask = Task { [weak self] in
            var left = seconds
            while left > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                left -= 1
                self.postCoolLeft = left
                if (seconds - left) % 4 == 0 && left > 0 {
                    self.breathIn.toggle()
                    TrainingCue.breath(4, inhale: self.breathIn)
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.postCoolLeft = nil
            onFinished()
        }
    }

    func skipPostCooldown() {
        postTask?.cancel()
        postTask = nil
        postCoolLeft = nil
    }

    func end() {
        task?.cancel()
        postTask?.cancel()
        HapticCoachEngine.shared.unregisterRecoveryHook(recoveryHookID)
        recoveryHookID = nil
        TrainingCue.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

struct EdgingPacerView: View {
    @StateObject private var r: EdgingRunner
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Query(sort: \EdgingSessionLog.date, order: .reverse) private var logs: [EdgingSessionLog]
    @Query private var settingsRows: [TrainerSettings]
    @State private var finishing = false
    @State private var score = 3
    @State private var released = false

    init(stage: Int, cooldown: Int) { _r = StateObject(wrappedValue: EdgingRunner(stage: stage, cooldown: cooldown)) }

    private var todayNonReleaseCount: Int {
        logs.filter { !$0.finishedWithRelease && Calendar.current.isDateInToday($0.date) }.count
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let postLeft = r.postCoolLeft {
                postCooldownView(postLeft)
            } else if let c = r.coolLeft {
                cooldownView(c)
            } else {
                runView
            }
            if phase != .active { PrivacyCover() }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.3), value: r.coolLeft == nil && r.postCoolLeft == nil)
        .sheet(isPresented: $finishing) { finishSheet }
        .onDisappear { r.end() }
    }

    private var runView: some View {
        let advisories = EdgingAdvisor.advisories(
            todayNonReleaseCount: todayNonReleaseCount,
            elapsedSec: Double(r.elapsed),
            startDate: r.startedAt
        )
        return VStack(spacing: 16) {
            HStack {
                Button {
                    if !r.started && r.elapsed == 0 {
                        r.end()
                        dismiss()
                    } else {
                        finishing = true
                    }
                } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("끝내기")
                Spacer()
                Text("\(r.stage)단계 · 스톱 \(r.stops)/5").font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.7))
            }
            ForEach(advisories) { adv in
                HStack(spacing: 8) {
                    Image(systemName: adv.kind == .congestion ? "exclamationmark.triangle.fill" : "moon.stars.fill")
                        .foregroundStyle(AppTheme.neonAmber)
                        .font(.system(size: 13))
                    Text(verbatim: "\(adv.title) — \(adv.message)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassEffect(.regular.tint(AppTheme.neonAmber.opacity(0.22)), in: .rect(cornerRadius: 14))
            }
            Spacer()
            Text(time(r.elapsed)).font(.system(size: 64, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white)
            Text(r.started ? (r.readyToFinish ? "5회 통과 · 6번째에 마무리하거나 비사정으로 끝내요" : "흥분 7–8/10에서 화면 아무 곳이나 누르세요")
                 : "시작하면 30초마다 ‘괄약근 힘 빼기’ 신호가 와요")
                .font(.subheadline).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
            Spacer()
            GlassEffectContainer(spacing: 10) {
                if r.started && r.readyToFinish {
                    Button { finishing = true } label: { Text("마무리 기록").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                } else if r.started {
                    Button { finishing = true } label: { Text("끝내기").frame(maxWidth: .infinity) }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                } else {
                    Button { r.start() } label: { Label("시작", systemImage: "play.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                }
            }
        }
        .padding(20)
        .contentShape(Rectangle())
        .onTapGesture { r.stop() }
    }

    private func cooldownView(_ left: Int) -> some View {
        VStack(spacing: 22) {
            CooldownGuideCapsule(remaining: left, total: r.cooldown, breathIn: r.breathIn, onResume: { r.resumeNow() })
            Spacer()
            Circle()
                .fill(Color.blue.opacity(0.28))
                .frame(width: 200, height: 200)
                .scaleEffect(r.breathIn ? 1.0 : 0.6)
                .animation(.easeInOut(duration: 4), value: r.breathIn)
                .overlay { Text(r.breathIn ? "들숨 · 골반 힘 빼기" : "날숨").font(.headline).foregroundStyle(.white) }
            Text("\(left)초").font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white)
            Text("자극을 멈추고 괄약근을 풀어요. 충동이 가라앉으면 자동으로 다시 시작해요.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
            Spacer()
            Button("지금 재개") { r.resumeNow() }.buttonStyle(.glass).controlSize(.large)
        }
        .padding(24)
    }

    private func postCooldownView(_ left: Int) -> some View {
        VStack(spacing: 22) {
            CooldownGuideCapsule(remaining: left, total: 120, breathIn: r.breathIn)
            Spacer()
            Circle()
                .fill(AppTheme.neonCyan.opacity(0.22))
                .frame(width: 200, height: 200)
                .scaleEffect(r.breathIn ? 1.0 : 0.62)
                .animation(.easeInOut(duration: 4), value: r.breathIn)
                .overlay {
                    VStack(spacing: 6) {
                        Text(verbatim: r.breathIn ? "코로 들숨" : "입으로 날숨").font(.headline)
                        Text(verbatim: "역케겔 · 힘 풀기").font(.caption).foregroundStyle(AppTheme.neonCyan)
                    }
                    .foregroundStyle(.white)
                }
            Text(time(left)).font(.system(size: 48, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white)
            Text(verbatim: "비사정 종료 후 2분 복식호흡·역케겔로 골반 긴장과 울혈을 풀어요.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            Spacer()
            Button("바로 건너뛰기") {
                r.skipPostCooldown()
                r.end()
                dismiss()
            }
            .buttonStyle(.glassProminent)
            .tint(AppTheme.neonCyan)
            .controlSize(.large)
        }
        .padding(24)
    }

    private var finishSheet: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    ValueRow(title: "시간", value: time(r.elapsed))
                    Hairline()
                    ValueRow(title: "스톱-이완", value: "\(r.stops)회", caption: "임계점에서 멈추고 힘을 푼 횟수예요. 5번이 목표예요.")
                    if let first = r.firstThresholdSec {
                        Hairline()
                        ValueRow(title: "첫 임계점 도달", value: time(first))
                    }
                }
                BentoCard {
                    Text(verbatim: "끝낸 방식").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                    ChipPicker(options: [false, true], selection: $released,
                               title: { $0 ? "마무리" : "비사정 종료" }, color: AppTheme.neonViolet)
                    Hairline()
                    StepperRow(title: "이완이 잘 됐나요", caption: "골반 힘이 잘 풀렸으면 5에 가깝게 골라요.",
                               value: $score, range: 1...5, unit: "/5")
                }
            }
            .navigationTitle("세션 기록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("계속하기") { finishing = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        save()
                        finishing = false
                        let wantCooldown = !released && (settingsRows.first?.postEdgingCooldownEnabled ?? true)
                        if wantCooldown {
                            r.startPostCooldown(seconds: 120) {
                                r.end()
                                dismiss()
                            }
                        } else {
                            r.end()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("기록 없이 나가기", role: .destructive) { r.end(); dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        let log = EdgingSessionLog(stage: r.stage)
        log.totalDurationSec = Double(r.elapsed)
        log.stopCycleCount = r.stops
        log.finishedWithRelease = released
        log.relaxationScore = score
        log.firstThresholdSec = r.firstThresholdSec.map(Double.init)
        ctx.insert(log)
        // 3번 연속 10분 이상 + 스톱 5회 이상이면 다음 단계
        let recent = [EdgingSessionSummary(stage: r.stage, durationSec: Double(r.elapsed), stops: r.stops)]
            + logs.prefix(2).map { EdgingSessionSummary(stage: $0.stage, durationSec: $0.totalDurationSec, stops: $0.stopCycleCount) }
        if let s = settingsRows.first, PFMTProgram.shouldAdvance(stage: s.edgingStage, recent: recent) {
            s.edgingStage += 1
        }
        try? ctx.save()
        LibidoQuickLog.record(type: released ? .soloRelease : .soloEdgingOnly, context: ctx)
    }

    private func time(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
}

// MARK: - 설정

private struct TrainerSettingsSheet: View {
    @Bindable var settings: TrainerSettings
    @Environment(\.dismiss) private var dismiss
    @State private var autoWeek = true

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    SectionHeaderRow("케겔 프로그램", term: "케겔")
                    ToggleRow(title: "시작일로 주차 자동 계산", isOn: $autoWeek, tint: AppTheme.neonCyan)
                    if autoWeek {
                        DatePicker("시작일", selection: $settings.programStartDate, in: ...Date(), displayedComponents: .date)
                            .foregroundStyle(AppTheme.textPrimary)
                    } else {
                        StepperRow(title: "지금 주차", value: Binding(get: { max(1, settings.currentProgramWeek) },
                                                                 set: { settings.currentProgramWeek = $0 }),
                                   range: 1...12, unit: "주차")
                    }
                }
                BentoCard {
                    SectionHeaderRow("엣징", term: "엣징")
                    StepperRow(title: "쿨다운", caption: "멈춘 뒤 다시 시작하기까지 쉬는 시간이에요.",
                               value: $settings.cooldownSec, range: 10...60, step: 5, unit: "초")
                    Hairline()
                    ToggleRow(title: "종료 시 2분 역케겔 쿨다운",
                              caption: "비사정 종료 후 2분 복식호흡·역케겔 가이드를 띄워요. 종료 화면에서 바로 건너뛸 수 있어요.",
                              isOn: $settings.postEdgingCooldownEnabled, tint: AppTheme.neonCyan)
                    Hairline()
                    Text(verbatim: "엣징 단계").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                    ChipPicker(options: [1, 2, 3], selection: $settings.edgingStage, title: { "\($0)단계" }, color: AppTheme.neonViolet)
                }
                BentoCard {
                    SectionHeaderRow("신호")
                    SliderRow(title: "진동 세기", value: $settings.hapticIntensityScale, range: 0.3...1.0, step: 0.05,
                              format: { "\(Int($0 * 100))%" }, tint: AppTheme.neonCyan)
                    Hairline()
                    Text(verbatim: "이어폰 연결 시").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                    ChipPicker(options: AudioPulseCoach.Mode.allCases.map(\.rawValue), selection: $settings.audioPulseMode,
                               title: { raw in AudioPulseCoach.Mode.allCases.first { $0.rawValue == raw }?.title ?? raw },
                               color: AppTheme.neonCyan)
                    Hairline()
                    SliderRow(title: "소리 크기", value: Binding(get: { Double(settings.audioPulseVolume) },
                                                              set: { settings.audioPulseVolume = Float($0) }),
                              range: 0.1...1.0, step: 0.05, format: { "\(Int($0 * 100))%" }, tint: AppTheme.neonCyan)
                    MicroCaption("소리는 에어팟·이어폰이 연결돼 있을 때만 나요. 스피커로는 실수로 들리지 않게 자동으로 꺼져요.")
                    Hairline()
                    PrimaryActionButton(title: "진동·신호 테스트 (1초)", icon: "iphone.radiowaves.left.and.right",
                                        color: AppTheme.neonCyan, filled: false) {
                        TrainingCue.apply(settings)
                        _ = HapticCoachEngine.shared.ensureRunning()
                        HapticCoachEngine.shared.contract(1.0)
                    }
                }
                BentoCard {
                    SectionHeaderRow("케겔 알림")
                    ForEach([8, 12, 18, 22], id: \.self) { h in
                        ToggleRow(title: "\(h)시", isOn: Binding(get: { settings.dailyReminderHours.contains(h) }, set: { on in
                            if on { settings.dailyReminderHours.append(h) } else { settings.dailyReminderHours.removeAll { $0 == h } }
                        }), tint: AppTheme.neonCyan)
                    }
                    MicroCaption("정한 시간에 '케겔 루틴 시간' 알림을 보내요.")
                }
            }
            .navigationTitle("트레이너 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") {
                        if autoWeek { settings.currentProgramWeek = 0 }
                        else if settings.currentProgramWeek == 0 { settings.currentProgramWeek = 1 }
                        TrainingCue.apply(settings)
                        TrainerReminder.reschedule(hours: settings.dailyReminderHours)
                        dismiss()
                    }
                }
            }
            .onAppear { autoWeek = settings.currentProgramWeek == 0 }
            .presentationBackground(AppTheme.bgBase)
        }
    }
}

enum TrainerReminder {
    static func reschedule(hours: [Int]) {
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: (0..<24).map { "trainer.\($0)" })
        for h in Set(hours) {
            let content = UNMutableNotificationContent()
            content.title = "케겔 루틴 시간"
            content.body = "오늘 루틴을 아직 안 했다면 지금 해 보세요."
            content.sound = .default
            let trig = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: h, minute: 0), repeats: true)
            c.add(UNNotificationRequest(identifier: "trainer.\(h)", content: content, trigger: trig))
        }
    }
}
