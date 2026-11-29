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

    var body: some View {
        let week = settings?.week ?? 1
        let plan = PFMTProgram.plan(week: week)
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(week)주차").font(.system(size: 34, weight: .bold, design: .rounded))
                        Text(PFMTProgram.stageName(week: week)).font(.headline).foregroundStyle(.secondary)
                        Spacer()
                        Text("오늘 \(todayKegel)/3").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    let l = PFMTProgram.level(week: week)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("지근 \(Int(l.slowContract))초 조이기 / \(Int(l.slowRest))초 풀기 × \(l.slowReps)")
                        Text("속근 1초 조이기 / \(Int(l.fastRest))초 풀기 × \(l.fastReps)")
                        Text("역케겔 들숨 \(Int(l.inhale))초\(l.hold > 0 ? " + \(Int(l.hold))초 유지" : "") / 날숨 \(Int(l.exhale))초 × \(l.reverseReps)")
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    Text("약 \(Int(PFMTProgram.totalSeconds(plan) / 60) + 1)분 · 화면을 보지 않고 진동만 따라 하면 돼요")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            } header: {
                Text("케겔 + 역케겔 루틴")
            } footer: {
                Text("수축만 반복하면 골반저근이 오히려 굳을 수 있어서, 마지막 역케겔(힘 빼기) 쿨다운은 건너뛸 수 없어요.")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("스톱-스타트 \(settings?.edgingStage ?? 1)단계").font(.headline)
                        Spacer()
                        Text("쿨다운 \(settings?.cooldownSec ?? 25)초").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(stageText(settings?.edgingStage ?? 1)).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Text("엣징 트레이너 (5+1)")
            } footer: {
                Text("임계점(흥분 7~8/10)에서 멈추고 괄약근을 풀며 호흡하는 걸 5번 반복한 뒤 6번째에 마무리해요. 10~15분을 3번 연속 채우면 다음 단계로 올라가요.")
            }

            if !kegelLogs.isEmpty || !edgeLogs.isEmpty {
                Section("최근 기록") {
                    ForEach(recentRows) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.text)
                            Text(row.sub).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
            } footer: {
                Text("참고한 연구: Pastore 2014(골반저근 재활과 사정 지연), Dorey 2005(발기 기능), 2023 스톱-스타트+괄약근 이완 비교 임상(PMC10414676), Milios 2020. 통증이나 배뇨 문제가 있으면 비뇨의학과 상담을 먼저 받으세요.")
            }
        }
        .navigationTitle("트레이너")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("트레이너 설정")
            }
        }
        .safeAreaInset(edge: .bottom) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button { runningKegel = true } label: {
                        Label("케겔 시작", systemImage: "waveform.path").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    Button { runningEdge = true } label: {
                        Label("엣징 시작", systemImage: "timer").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
                .font(.body.weight(.semibold))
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
                       + (l.relaxationScore > 0 ? " · 이완 \(l.relaxationScore)/5" : ""))
        }
        return Array(k + e)
    }
}

// MARK: - 케겔 세션

@MainActor
final class KegelRunner: ObservableObject {
    let steps: [PFMTProgram.Step]
    let week: Int
    @Published private(set) var index = 0
    @Published private(set) var left = 0.0
    @Published private(set) var running = false
    @Published private(set) var finished = false
    private var task: Task<Void, Never>?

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
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            while let self, self.running, let st = self.current {
                if self.left <= 0 { self.left = st.seconds; TrainingCue.step(st) }
                try? await Task.sleep(nanoseconds: 100_000_000)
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
final class EdgingRunner: ObservableObject {
    let stage: Int
    let cooldown: Int
    @Published private(set) var elapsed = 0
    @Published private(set) var stops = 0
    @Published private(set) var coolLeft: Int?
    @Published private(set) var breathIn = true
    @Published private(set) var started = false
    private var task: Task<Void, Never>?

    init(stage: Int, cooldown: Int) {
        self.stage = stage
        self.cooldown = cooldown
    }

    var readyToFinish: Bool { stops >= 5 }

    func start() {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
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
        guard started, coolLeft == nil else { return }
        stops += 1
        coolLeft = cooldown
        breathIn = true
        TrainingCue.breath(4, inhale: true)
    }

    func resumeNow() { coolLeft = nil }

    func end() {
        task?.cancel()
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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let c = r.coolLeft {
                cooldownView(c)
            } else {
                runView
            }
            if phase != .active { PrivacyCover() }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.3), value: r.coolLeft == nil)
        .sheet(isPresented: $finishing) { finishSheet }
        .onDisappear { r.end() }
    }

    private var runView: some View {
        VStack(spacing: 22) {
            HStack {
                Button { finishing = true } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("끝내기")
                Spacer()
                Text("\(r.stage)단계 · 스톱 \(r.stops)/5").font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Text(time(r.elapsed)).font(.system(size: 64, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white)
            Text(r.started ? (r.readyToFinish ? "5회 통과 · 6번째에 마무리하거나 비사정으로 끝내요" : "흥분 7~8/10에서 화면 아무 곳이나 누르세요")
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

    private var finishSheet: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("시간", value: time(r.elapsed))
                    LabeledContent("스톱-이완", value: "\(r.stops)회")
                }
                Section {
                    Picker("끝낸 방식", selection: $released) {
                        Text("비사정 종료").tag(false)
                        Text("마무리").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Stepper("이완이 잘 됐나요 \(score)/5", value: $score, in: 1...5)
                }
            }
            .navigationTitle("세션 기록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("계속하기") { finishing = false } }
                ToolbarItem(placement: .confirmationAction) { Button("저장") { save(); r.end(); dismiss() } }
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
            Form {
                Section {
                    Toggle("시작일로 주차 자동 계산", isOn: $autoWeek)
                    if autoWeek {
                        DatePicker("시작일", selection: $settings.programStartDate, in: ...Date(), displayedComponents: .date)
                    } else {
                        Stepper("\(max(1, settings.currentProgramWeek))주차", value: $settings.currentProgramWeek, in: 1...12)
                    }
                } header: { Text("케겔 프로그램") }
                Section {
                    Stepper("쿨다운 \(settings.cooldownSec)초", value: $settings.cooldownSec, in: 10...60, step: 5)
                    Picker("엣징 단계", selection: $settings.edgingStage) {
                        Text("1단계").tag(1)
                        Text("2단계").tag(2)
                        Text("3단계").tag(3)
                    }
                } header: { Text("엣징") }
                Section {
                    VStack(alignment: .leading) {
                        Text("진동 세기 \(Int(settings.hapticIntensityScale * 100))%")
                        Slider(value: $settings.hapticIntensityScale, in: 0.3...1.0)
                    }
                    Picker("이어폰 연결 시", selection: $settings.audioPulseMode) {
                        ForEach(AudioPulseCoach.Mode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    VStack(alignment: .leading) {
                        Text("소리 크기 \(Int(settings.audioPulseVolume * 100))%")
                        Slider(value: $settings.audioPulseVolume, in: 0.1...1.0)
                    }
                } header: {
                    Text("신호")
                } footer: {
                    Text("소리는 에어팟·이어폰이 연결돼 있을 때만 나요. 스피커로는 실수로 들리지 않게 자동으로 꺼져요.")
                }
                Section {
                    ForEach([8, 12, 18, 22], id: \.self) { h in
                        Toggle("\(h)시", isOn: Binding(get: { settings.dailyReminderHours.contains(h) }, set: { on in
                            if on { settings.dailyReminderHours.append(h) } else { settings.dailyReminderHours.removeAll { $0 == h } }
                        }))
                    }
                } header: {
                    Text("케겔 알림")
                } footer: {
                    Text("정한 시간에 ‘케겔 루틴 시간’ 알림을 보내요.")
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
