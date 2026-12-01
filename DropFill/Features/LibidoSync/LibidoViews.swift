import SwiftData
import SwiftUI
import UserNotifications

/// 원탭 기록 (다른 모듈에서도 씀)
@MainActor
enum LibidoQuickLog {
    /// released: 관계 기록에서 사정했는지 (false면 count 0으로 저장해 비축을 깎지 않음)
    static func record(type: LibidoLog.Kind, score: Int? = nil, released: Bool = true, at date: Date = Date(),
                       context ctx: ModelContext) {
        let l = LibidoLog(kind: type, at: date, count: type == .partnerIntimacy && !released ? 0 : 1)
        l.conditionScore = score
        ctx.insert(l)
        try? ctx.save()
        LibidoNotifier.reschedule(context: ctx)
    }

    /// 오늘 솔로 기록이 있으면 횟수 +1, 없으면 새로 1회
    static func addSoloToday(context ctx: ModelContext) {
        let cal = Calendar.current
        let kind = LibidoLog.Kind.soloRelease.rawValue
        let all = (try? ctx.fetch(FetchDescriptor<LibidoLog>(predicate: #Predicate { $0.type == kind }))) ?? []
        if let t = all.first(where: { cal.isDateInToday($0.timestamp) }) {
            t.count += 1
            t.timestamp = max(t.timestamp, Date())
            try? ctx.save()
            LibidoNotifier.reschedule(context: ctx)
        } else {
            record(type: .soloRelease, context: ctx)
        }
    }

    static func input(context ctx: ModelContext) -> (LibidoInput, EnergySaveConfig?) {
        let cfg = (try? ctx.fetch(FetchDescriptor<EnergySaveConfig>()))?.first
        return (input(logs: (try? ctx.fetch(FetchDescriptor<LibidoLog>())) ?? [],
                      records: (try? ctx.fetch(FetchDescriptor<CycleRecord>())) ?? [],
                      cycleSettings: (try? ctx.fetch(FetchDescriptor<CycleSettings>()))?.first,
                      config: cfg), cfg)
    }

    /// 이미 가진 목록(@Query)으로 만들기 — 화면을 그릴 때마다 DB를 다시 읽지 않게
    static func input(logs: [LibidoLog], records: [CycleRecord], cycleSettings cs: CycleSettings?,
                      config cfg: EnergySaveConfig?) -> LibidoInput {
        let periods = records.map(\.period)
        let stats = CycleCalculator.stats(periods: periods, defaultCycle: cs?.defaultCycleLength ?? 28,
                                          defaultPeriod: cs?.defaultPeriodLength ?? 5,
                                          excludeOutliers: cs?.excludeOutliers ?? true)
        var i = LibidoInput(events: logs.map { .init(kind: $0.kind, date: $0.timestamp, count: $0.count, score: $0.conditionScore) },
                            periods: periods, cycleStats: stats)
        if let c = cfg {
            i.targetSaveHours = c.targetSaveHours
            i.leadDays = c.leadDaysBeforeLowRisk
            i.weeklySoloLimit = c.weeklySoloLimit
            i.includeWeekends = c.includeWeekends
            i.customTargetDates = c.customTargetDates
        }
        return i
    }
}

/// '에너지 비축 목표 달성' 알림
enum LibidoNotifier {
    static let id = "libido.peak"

    @MainActor
    static func reschedule(context ctx: ModelContext) {
        let input = LibidoQuickLog.input(context: ctx).0
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: [id])
        guard !UITestMode.underTests, let t = LibidoStateEngine.peakTime(input) else { return }
        // 그 시각에 저위험 구간이거나 목표일일 때만
        let state = LibidoStateEngine.evaluate(input, now: t.addingTimeInterval(60)).state
        guard state == .peakReady else { return }
        let content = UNMutableNotificationContent()
        content.title = "에너지 비축 목표(\(input.targetSaveHours)시간) 달성 — 실전 피크 상태"
        content.body = "저위험 구간이고 목표 비축 시간을 채웠어요."
        content.sound = .default
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: t)
        c.add(UNNotificationRequest(identifier: id, content: content,
                                    trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
    }
}

// MARK: - 대시보드

struct LibidoSyncDashboardView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \LibidoLog.timestamp, order: .reverse) private var logs: [LibidoLog]
    @Query private var configs: [EnergySaveConfig]
    @Query private var records: [CycleRecord]
    @Query private var cycleSettings: [CycleSettings]
    @State private var partnerSheet = false
    @State private var showSettings = false
    @State private var tick = Date()

    private var cfg: EnergySaveConfig? { configs.first }

    var body: some View {
        let input = LibidoQuickLog.input(logs: logs, records: records, cycleSettings: cycleSettings.first, config: cfg)
        let r = LibidoStateEngine.evaluate(input, now: tick)
        let rec = OptimalSaveAnalyzer.recommend(input.events, now: tick)
        let target = Double(cfg?.targetSaveHours ?? 48)
        OLEDScroll {
            BentoCard(accent: color(r.state)) {
                HStack(alignment: .center, spacing: 18) {
                    MetricRing(progress: min(1, (r.hoursSaved ?? 0) / max(target, 1)),
                               value: r.hoursSaved.map { "\(Int($0))h" } ?? "–", label: "/ \(Int(target))h 목표",
                               color: color(r.state), size: 124)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) {
                            StatusPill(text: r.state.title, color: color(r.state), icon: r.state.symbol)
                            if let term = r.state.glossaryTerm { InfoTooltipButton(term: term) }
                        }
                        Text(verbatim: r.reason).font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: "최근 7일 사정 \(r.weeklyTotal)회 (솔로 \(r.weeklySolo) · 관계 \(r.weeklyTotal - r.weeklySolo))")
                            .font(.system(size: 13)).foregroundStyle(AppTheme.textSecondary)
                    }
                }
                MicroCaption(r.state.detail)
            }

            BentoCard {
                SectionHeaderRow(title: "개인 최적 비축 구간", term: "에너지 비축") { EmptyView() }
                if let rec {
                    Text(verbatim: rec.text).font(.system(size: 15, weight: .semibold)).foregroundStyle(AppTheme.neonGreen)
                    MicroCaption("관계 \(rec.samples)번의 컨디션 점수로 계산했어요.")
                    PrimaryActionButton(title: "목표에 적용", color: AppTheme.neonGreen, filled: false) {
                        cfg?.targetSaveHours = rec.hours.target
                        if rec.freq != .f4plus { cfg?.weeklySoloLimit = rec.freq.limit }
                        try? ctx.save()
                        LibidoNotifier.reschedule(context: ctx)
                    }
                } else {
                    MicroCaption("관계 후 컨디션 점수를 \(OptimalSaveAnalyzer.minSamples)번 이상 남기면 나에게 맞는 비축 시간과 빈도를 찾아 줘요.")
                }
            }

            BentoCard {
                NavigationLink { SoloLogEditorView() } label: {
                    BentoRow(icon: "calendar.badge.plus", color: AppTheme.neonAmber, title: "날짜·횟수 직접 입력",
                             caption: "지난 기록을 달력에서 한꺼번에 적어요.")
                }
                .buttonStyle(.plain)
            }

            if !logs.isEmpty {
                BentoCard {
                    SectionHeaderRow("최근 기록")
                    ForEach(Array(logs.prefix(12))) { l in
                        HStack {
                            Text(verbatim: l.kind.title + (l.kind == .soloRelease && l.count > 1 ? " \(l.count)회" : "")
                                 + (l.kind == .partnerIntimacy && !l.released ? " (비사정)" : ""))
                                .font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                            if let s = l.conditionScore {
                                Text(verbatim: "컨디션 \(s)/5").font(AppTheme.caption).foregroundStyle(AppTheme.textSecondary)
                            }
                            Spacer()
                            Text(verbatim: l.timestamp.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "ko_KR"))))
                                .font(AppTheme.caption).foregroundStyle(AppTheme.textSecondary)
                        }
                        .contextMenu {
                            Button("지우기", systemImage: "trash", role: .destructive) { ctx.delete(l); try? ctx.save() }
                        }
                    }
                    MicroCaption("기록을 길게 누르면 지울 수 있어요.", color: AppTheme.textTertiary)
                }
            }
        }
        .navigationTitle("컨디션")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("비축 설정")
            }
        }
        .safeAreaBar(edge: .bottom) {
            HStack(spacing: 8) {
                quick("솔로 완료", "plus", AppTheme.neonAmber) { LibidoQuickLog.addSoloToday(context: ctx); tick = Date() }
                quick("엣징(비사정)", "hand.raised", AppTheme.neonViolet) { LibidoQuickLog.record(type: .soloEdgingOnly, context: ctx); tick = Date() }
                quick("관계", "heart", AppTheme.neonPink) { partnerSheet = true }
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
        .sheet(isPresented: $partnerSheet) { PartnerLogSheet { score, released in
            LibidoQuickLog.record(type: .partnerIntimacy, score: score, released: released, context: ctx)
            tick = Date()
        } }
        .sheet(isPresented: $showSettings) { if let c = cfg { EnergySaveSettingsSheet(config: c) } }
        .onAppear {
            if configs.isEmpty { ctx.insert(EnergySaveConfig()); try? ctx.save() }
            tick = Date()
        }
    }

    private func quick(_ title: String, _ icon: String, _ c: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                Text(verbatim: title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(c)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(AppTheme.bgElevated, in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(c.opacity(0.4), lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }

    private func color(_ s: LibidoState) -> Color {
        switch s {
        case .energySave: return AppTheme.neonAmber
        case .peakReady: return AppTheme.neonGreen
        case .freeWindow: return AppTheme.textSecondary
        case .sensitivityReset: return AppTheme.neonCyan
        case .recovery: return AppTheme.neonPink
        }
    }
}

extension LibidoState {
    var glossaryTerm: String? {
        switch self {
        case .energySave: return "에너지 비축"
        case .peakReady: return "실전 피크"
        case .sensitivityReset: return "감도 리셋"
        case .recovery: return "회복기"
        case .freeWindow: return nil
        }
    }
}

private struct PartnerLogSheet: View {
    var onSave: (Int, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var score = 4
    @State private var released = true

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    SectionHeaderRow("컨디션")
                    ChipPicker(options: [1, 2, 3, 4, 5], selection: $score, title: { "\($0)" }, color: AppTheme.neonPink)
                    MicroCaption("1 = 별로, 5 = 최고. 이 점수로 나에게 맞는 비축 시간을 찾아요.")
                }
                BentoCard {
                    ToggleRow(title: "사정했어요", caption: released
                              ? "비축 시간이 0부터 다시 시작되고, 24시간 '관계 후 회복'으로 바뀌어요."
                              : "비사정이면 비축 시간은 그대로예요.", isOn: $released, tint: AppTheme.neonPink)
                }
            }
            .navigationTitle("관계 기록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("저장") { onSave(score, released); dismiss() } }
            }
        }
        .presentationDetents([.height(400)])
        .presentationBackground(AppTheme.bgBase)
    }
}

private struct EnergySaveSettingsSheet: View {
    @Bindable var config: EnergySaveConfig
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var newDate = Date()

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    StepperRow(title: "비축 목표", caption: PlainLanguageGuide.entry("에너지 비축")?.easy,
                               value: $config.targetSaveHours, range: 12...168, step: 12, unit: "시간")
                    Hairline()
                    StepperRow(title: "저위험 구간 며칠 전부터 비축", value: $config.leadDaysBeforeLowRisk, range: 0...5, unit: "일")
                    Hairline()
                    StepperRow(title: "주간 솔로 상한", value: $config.weeklySoloLimit, range: 1...14, unit: "회")
                    Hairline()
                    StepperRow(title: "열기 전 쉬어 가기", caption: "비축·리셋 중 사이트·보관함을 열 때 기다리는 시간이에요.",
                               value: $config.softLockCooldownSec, range: 0...60, step: 5, unit: "초")
                    Hairline()
                    ToggleRow(title: "주말(토요일)도 목표일로", isOn: $config.includeWeekends, tint: AppTheme.neonAmber)
                }
                BentoCard {
                    SectionHeaderRow("기념일 · 목표일")
                    ForEach(config.customTargetDates.sorted(), id: \.self) { d in
                        HStack {
                            Text(verbatim: d.formatted(.dateTime.year().month().day().locale(Locale(identifier: "ko_KR"))))
                                .foregroundStyle(AppTheme.textPrimary)
                            Spacer()
                            Button(role: .destructive) { config.customTargetDates.removeAll { $0 == d } } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(AppTheme.neonCrimson)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack {
                        DatePicker("날짜", selection: $newDate, in: Date()..., displayedComponents: .date)
                            .foregroundStyle(AppTheme.textPrimary)
                        Button("추가") { config.customTargetDates.append(Calendar.current.startOfDay(for: newDate)) }
                    }
                }
            }
            .navigationTitle("비축 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { try? ctx.save(); LibidoNotifier.reschedule(context: ctx); dismiss() }
                }
            }
        }
        .presentationBackground(AppTheme.bgBase)
    }
}

// MARK: - 자위일·횟수 직접 입력

struct SoloLogEditorView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \LibidoLog.timestamp, order: .reverse) private var logs: [LibidoLog]
    @State private var month = Date()
    @State private var selected: Set<Date> = []
    @State private var editing: PickedDay?

    private let cal = Calendar.current
    private var solos: [LibidoLog] { logs.filter { $0.kind == .soloRelease } }

    private func count(on d: Date) -> Int {
        solos.filter { cal.isDate($0.timestamp, inSameDayAs: d) }.reduce(0) { $0 + $1.count }
    }

    var body: some View {
        OLEDScroll {
            BentoCard {
                SoloMonthGrid(month: $month, selected: $selected, count: count(on:)) { d in editing = PickedDay(date: d) }
                MicroCaption("날짜를 길게 누르면 여러 날을 골라 한 번에 넣을 수 있어요. 숫자는 그날 횟수예요.")
            }
            if !selected.isEmpty {
                PrimaryActionButton(title: "선택한 \(selected.count)일에 1회씩 추가", icon: "plus", color: AppTheme.neonAmber) {
                    for d in selected { addOne(on: d) }
                    selected = []
                }
                PrimaryActionButton(title: "선택 해제", color: AppTheme.textPrimary, filled: false) { selected = [] }
            }
        }
        .navigationTitle("솔로 기록")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { p in DayCountSheet(date: p.date) }
    }

    private func addOne(on d: Date) {
        if let l = solos.first(where: { cal.isDate($0.timestamp, inSameDayAs: d) }) {
            l.count += 1
        } else {
            let noon = cal.date(bySettingHour: 21, minute: 0, second: 0, of: d) ?? d
            ctx.insert(LibidoLog(kind: .soloRelease, at: min(noon, Date())))
        }
        try? ctx.save()
        LibidoNotifier.reschedule(context: ctx)
    }
}

private struct SoloMonthGrid: View {
    @Binding var month: Date
    @Binding var selected: Set<Date>
    let count: (Date) -> Int
    let onTap: (Date) -> Void
    private let cal = CycleCalculator.calendar

    private var start: Date { cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month }
    private var cells: [Date?] {
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        let n = cal.range(of: .day, in: .month, for: start)?.count ?? 30
        return Array(repeating: nil, count: lead) + (0..<n).map { CycleCalculator.add($0, to: start) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(start.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "ko_KR")))).font(.headline)
                Spacer()
                Button { month = cal.date(byAdding: .month, value: -1, to: start) ?? month } label: { Image(systemName: "chevron.left") }
                Button { month = cal.date(byAdding: .month, value: 1, to: start) ?? month } label: { Image(systemName: "chevron.right") }
                    .disabled(cal.date(byAdding: .month, value: 1, to: start).map { $0 > Date() } ?? true)
            }
            .buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(["일", "월", "화", "수", "목", "금", "토"], id: \.self) { Text($0).font(.caption2).foregroundStyle(.secondary) }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, d in
                    if let d {
                        let n = count(d)
                        let future = d > Date()
                        let isSel = selected.contains(d)
                        VStack(spacing: 2) {
                            Text("\(cal.component(.day, from: d))").font(.callout.monospacedDigit())
                            Text(n > 0 ? (n >= 5 ? "5+" : "\(n)") : " ").font(.caption2.weight(.bold)).foregroundStyle(AppTheme.neonAmber)
                        }
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSel ? AppTheme.neonAmber.opacity(0.3) : (n > 0 ? AppTheme.neonAmber.opacity(0.1) : Color.clear)))
                        .opacity(future ? 0.3 : 1)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !future else { return }
                            if !selected.isEmpty { toggle(d) } else { onTap(d) }
                        }
                        .onLongPressGesture { if !future { toggle(d) } }
                        .accessibilityLabel("\(cal.component(.day, from: d))일, \(n)회")
                    } else {
                        Color.clear.frame(height: 42)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func toggle(_ d: Date) { if selected.contains(d) { selected.remove(d) } else { selected.insert(d) } }
}

private struct DayCountSheet: View {
    let date: Date
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \LibidoLog.timestamp) private var logs: [LibidoLog]
    @State private var count = 0
    @State private var time: LibidoLog.TimeOfDay?

    private var existing: LibidoLog? {
        logs.first { $0.kind == .soloRelease && Calendar.current.isDate($0.timestamp, inSameDayAs: date) }
    }

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    StepperRow(title: count == 0 ? "기록 없음" : "횟수", value: $count, range: 0...9, unit: "회")
                    Hairline()
                    Text(verbatim: "시간대").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                    ChipPicker(options: [nil] + LibidoLog.TimeOfDay.allCases.map(Optional.some), selection: $time,
                               title: { $0?.title ?? "모름" }, color: AppTheme.neonAmber)
                }
            }
            .navigationTitle(date.formatted(.dateTime.month().day().locale(Locale(identifier: "ko_KR"))))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("저장") { save(); dismiss() } }
            }
            .onAppear {
                count = existing?.count ?? 1
                time = existing?.timeOfDay.flatMap(LibidoLog.TimeOfDay.init(rawValue:))
            }
        }
        .presentationDetents([.height(300)])
        .presentationBackground(AppTheme.bgBase)
    }

    private func save() {
        if count == 0 {
            if let e = existing { ctx.delete(e) }
        } else {
            let hour = time == .morning ? 9 : time == .afternoon ? 15 : 22
            let at = min(Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date, Date())
            let l = existing ?? { let n = LibidoLog(kind: .soloRelease, at: at); ctx.insert(n); return n }()
            l.count = count
            l.timeOfDay = time?.rawValue
            if time != nil { l.timestamp = at }
        }
        try? ctx.save()
        LibidoNotifier.reschedule(context: ctx)
    }
}

// MARK: - 에너지 비축 중 보관함·브라우저를 열 때 잠깐 쉬어 가기

struct SoftLockGate<Content: View>: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var passed = false
    @State private var left = 0
    @State private var state: LibidoState = .freeWindow
    @State private var hours: Double?
    @State private var target = 48
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }

    var body: some View {
        Group {
            if passed {
                content()
            } else {
                VStack(spacing: 16) {
                    Spacer()
                    MetricRing(progress: min(1, (hours ?? 0) / Double(max(target, 1))),
                               value: hours.map { "\(Int($0))h" } ?? "–", label: "/ \(target)h",
                               color: state == .sensitivityReset ? AppTheme.neonCyan : AppTheme.neonAmber, size: 140)
                    HStack(spacing: 4) {
                        Text(verbatim: state == .sensitivityReset ? "감도 리셋 중" : "에너지 비축 중")
                            .font(.system(size: 22, weight: .bold)).foregroundStyle(AppTheme.textPrimary)
                        if let term = state.glossaryTerm { InfoTooltipButton(term: term) }
                    }
                    MicroCaption(state.detail).multilineTextAlignment(.center)
                    Spacer()
                    PrimaryActionButton(title: "나중에 하기", color: AppTheme.neonAmber) { dismiss() }
                    PrimaryActionButton(title: left > 0 ? "\(left)초 후 열 수 있어요" : "그래도 열기",
                                        color: AppTheme.textPrimary, filled: false) { passed = true }
                        .disabled(left > 0)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.bgBase)
                .task {
                    let (input, cfg) = LibidoQuickLog.input(context: ctx)
                    let r = LibidoStateEngine.evaluate(input)
                    state = r.state
                    hours = r.hoursSaved
                    target = cfg?.targetSaveHours ?? 48
                    left = r.state.softLockSeconds(cfg)
                    if left == 0 { passed = true; return }
                    while left > 0 {
                        try? await Task.sleep(for: .seconds(1))
                        left -= 1
                    }
                }
            }
        }
    }
}
