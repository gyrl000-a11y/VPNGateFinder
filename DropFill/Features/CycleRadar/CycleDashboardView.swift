import SwiftData
import SwiftUI

extension CyclePhase {
    var color: Color {
        switch self {
        case .period: return .pink
        case .follicularCaution: return .yellow
        case .fertile: return .red
        case .lutealLow: return .green
        case .overdue: return .orange
        case .unknown: return .gray
        }
    }

    /// 달력 칸을 칠할지
    var paints: Bool { self != .unknown && self != .overdue }
}

private func md(_ d: Date) -> String { d.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "ko_KR"))) }

// MARK: - 화면

struct CycleDashboardView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \CycleRecord.startDate, order: .reverse) private var records: [CycleRecord]
    @Query(sort: \CycleDailyLog.date, order: .reverse) private var logs: [CycleDailyLog]
    @Query private var settingsRows: [CycleSettings]

    @State private var month = Date()
    @State private var draft: RecordDraft?
    @State private var logDay: PickedDay?
    @State private var showSettings = false

    private var settings: CycleSettings? { settingsRows.first }
    private var periods: [CycleCalculator.Period] { records.map(\.period) }
    private var stats: CycleStats {
        CycleCalculator.stats(periods: periods,
                              defaultCycle: settings?.defaultCycleLength ?? 28,
                              defaultPeriod: settings?.defaultPeriodLength ?? 5,
                              excludeOutliers: settings?.excludeOutliers ?? true)
    }
    /// 끝난 날을 아직 안 적은 최근 기록
    private var openRecord: CycleRecord? {
        guard let r = records.first, r.endDate == nil,
              CycleCalculator.days(from: r.startDate, to: Date()) < 15 else { return nil }
        return r
    }
    private var recordsKey: String {
        records.map { "\($0.startDate.timeIntervalSince1970)-\($0.endDate?.timeIntervalSince1970 ?? 0)" }.joined(separator: ",")
    }
    private var settingsKey: String {
        guard let s = settings else { return "" }
        return "\(s.defaultCycleLength)-\(s.defaultPeriodLength)-\(s.notificationsEnabled)-\(s.pmsAlertDaysBefore)-\(s.excludeOutliers)"
    }

    var body: some View {
        let s = stats
        OLEDScroll {
            TodaySummary(periods: periods, stats: s)

            BentoCard {
                MonthCalendarView(month: $month, periods: periods, stats: s,
                                  intimacy: Set(logs.filter(\.hadIntimacy).map { CycleCalculator.calendar.startOfDay(for: $0.date) }),
                                  pms: Set(logs.filter { $0.pmsSeverity > 0 }.map { CycleCalculator.calendar.startOfDay(for: $0.date) })) {
                    logDay = PickedDay(date: $0)
                }
                PhaseLegend()
            }

            if !records.isEmpty {
                BentoCard {
                    SectionHeaderRow("통계")
                    ValueRow(title: "평균 주기", value: "\(s.avgCycle)일")
                    Hairline()
                    ValueRow(title: "주기 범위", value: s.sampleCount == 0 ? "—" : "\(s.minCycle)–\(s.maxCycle)일")
                    Hairline()
                    HStack(spacing: 4) {
                        ValueRow(title: "변동폭 (표준편차)", value: String(format: "%.1f일", s.stdDev),
                                 caption: PlainLanguageGuide.entry("표준편차")?.easy)
                        InfoTooltipButton(term: "표준편차")
                    }
                    Hairline()
                    ValueRow(title: "평균 생리 기간", value: "\(s.avgPeriodLength)일")
                    Hairline()
                    ValueRow(title: "계산에 쓴 주기", value: "\(s.sampleCount)개" + (s.excludedCount > 0 ? " · 이상치 \(s.excludedCount)개 제외" : ""))
                    if !s.withheld {
                        Hairline()
                        ValueRow(title: "가임기", value: "\(s.fertileStart)–\(s.fertileEnd)일째",
                                 caption: PlainLanguageGuide.entry("가임기")?.easy, valueColor: AppTheme.neonCrimson)
                        Hairline()
                        ValueRow(title: "PMS 예상", value: "\(s.pmsStart)–\(s.pmsEnd)일째",
                                 caption: PlainLanguageGuide.entry("PMS")?.easy, valueColor: AppTheme.neonAmber)
                    }
                }
            }

            BentoCard {
                SectionHeaderRow("기록")
                if records.isEmpty {
                    MicroCaption("아직 기록이 없어요.")
                }
                ForEach(Array(records.enumerated()), id: \.element.id) { i, r in
                    Button { draft = RecordDraft(r) } label: {
                        RecordRow(record: r, cycleLength: i + 1 < records.count
                                  ? CycleCalculator.days(from: records[i + 1].startDate, to: r.startDate) : nil)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("기록 지우기", systemImage: "trash", role: .destructive) { ctx.delete(r); try? ctx.save() }
                    }
                    if i < records.count - 1 { Hairline() }
                }
                if !records.isEmpty { MicroCaption("기록을 길게 누르면 지울 수 있어요.", color: AppTheme.textTertiary) }
            }

            MicroCaption("생리 시작·종료일만으로 계산하는 캘린더 방식이에요. 배란일은 주기마다 달라질 수 있어서 피임을 100% 보장하지 않는 참고 지표예요. 기록이 쌓일수록 신뢰도가 올라가요.",
                         color: AppTheme.textTertiary)
        }
        .navigationTitle("주기 레이더")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("주기 설정")
            }
        }
        .safeAreaBar(edge: .bottom) { actionBar }
        .sheet(item: $draft) { d in
            RecordSheet(draft: d) { saved in save(saved) }
        }
        .sheet(item: $logDay) { p in
            DayLogSheet(date: p.date, existing: log(on: p.date))
        }
        .sheet(isPresented: $showSettings) {
            if let st = settings { CycleSettingsSheet(settings: st, stats: s) }
        }
        .onAppear {
            if settingsRows.isEmpty { ctx.insert(CycleSettings()); try? ctx.save() }
            reschedule()
        }
        .onChange(of: recordsKey) { _, _ in reschedule() }
        .onChange(of: settingsKey) { _, _ in reschedule() }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if let open = openRecord {
                PrimaryActionButton(title: "생리 끝", icon: "drop.halffull", color: AppTheme.neonPink) {
                    open.endDate = CycleCalculator.calendar.startOfDay(for: Date())
                    try? ctx.save()
                }
            } else {
                PrimaryActionButton(title: "생리 시작", icon: "drop.fill", color: AppTheme.neonPink) { draft = RecordDraft(nil) }
            }
            PrimaryActionButton(title: "오늘 기록", icon: "square.and.pencil", color: AppTheme.textPrimary, filled: false) {
                logDay = PickedDay(date: Date())
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func log(on date: Date) -> CycleDailyLog? {
        let d = CycleCalculator.calendar.startOfDay(for: date)
        return logs.first { CycleCalculator.calendar.isDate($0.date, inSameDayAs: d) }
    }

    private func save(_ d: RecordDraft) {
        let cal = CycleCalculator.calendar
        let start = cal.startOfDay(for: d.start)
        let end = d.hasEnd ? cal.startOfDay(for: max(d.end, d.start)) : nil
        let note = d.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = d.record {
            r.startDate = start
            r.endDate = end
            r.note = note.isEmpty ? nil : note
        } else {
            ctx.insert(CycleRecord(startDate: start, endDate: end, note: note.isEmpty ? nil : note))
        }
        try? ctx.save()
    }

    private func reschedule() {
        guard let st = settings, !UITestMode.underTests else { return }
        CycleNotificationScheduler.reschedule(periods: periods, stats: stats,
                                              enabled: st.notificationsEnabled,
                                              pmsAlertDaysBefore: st.pmsAlertDaysBefore)
    }
}

// MARK: - 오늘 요약

private struct TodaySummary: View {
    let periods: [CycleCalculator.Period]
    let stats: CycleStats

    var body: some View {
        let today = Date()
        if periods.isEmpty {
            BentoCard {
                SectionHeaderRow("첫 기록을 기다리는 중")
                MicroCaption("아래 '생리 시작'으로 시작일을 적으면 오늘이 주기 며칠째인지, 다음 예정일과 구간을 계산해요.")
            }
        } else if let info = CycleCalculator.info(for: today, periods: periods, stats: stats, today: today) {
            let next = CycleCalculator.nextPeriodStart(periods: periods, stats: stats)
            let left = next.map { CycleCalculator.days(from: today, to: $0) }
            BentoCard(accent: info.phase.neon) {
                HStack(alignment: .center, spacing: 18) {
                    MetricRing(progress: Double(info.day) / Double(max(stats.avgCycle, 1)),
                               value: "\(info.day)일째", label: "주기", color: info.phase.neon, size: 124)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) {
                            StatusPill(text: info.phase.title, color: info.phase.neon, dot: true)
                            if let term = info.phase.glossaryTerm { InfoTooltipButton(term: term) }
                        }
                        if let next, let left {
                            Text(verbatim: left > 0 ? "다음 생리 \(md(next)) · D-\(left)"
                                 : left == 0 ? "오늘이 생리 예정일" : "예정일이 \(-left)일 지났어요")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(left < 0 ? AppTheme.neonAmber : AppTheme.textPrimary)
                        }
                        if info.isPMS {
                            StatusPill(text: "PMS 예상 구간", color: AppTheme.neonAmber, icon: "cloud.drizzle")
                        }
                        HStack(spacing: 4) {
                            Text(verbatim: "신뢰도 \(stats.confidence)%").font(.system(size: 13, weight: .bold))
                                .foregroundStyle(stats.confidence >= 70 ? AppTheme.neonGreen
                                                 : stats.confidence >= 40 ? AppTheme.neonAmber : AppTheme.textTertiary)
                            InfoTooltipButton(term: "신뢰도")
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule().fill(stats.confidence >= 70 ? AppTheme.neonGreen : AppTheme.neonAmber)
                                    .frame(width: g.size.width * Double(stats.confidence) / 100)
                            }
                        }
                        .frame(height: 6)
                    }
                }
                MicroCaption(info.phase.easyCaption)
                if stats.withheld {
                    MicroCaption(stats.sampleCount < 3
                                 ? "데이터 부족 — 안전일 판정 보류. 주기를 3번 이상 기록하면 구간을 계산해요."
                                 : "주기 변동이 커서(±\(String(format: "%.1f", stats.stdDev))일) 판정을 보류해요.",
                                 color: AppTheme.neonAmber)
                }
            }
        }
    }
}

extension CyclePhase {
    /// 미니 사전 항목 이름
    var glossaryTerm: String? {
        switch self {
        case .lutealLow: return "황체기"
        case .follicularCaution: return "난포기"
        case .fertile: return "가임기"
        default: return nil
        }
    }

    /// 지금 구간을 쉬운 말로
    var easyCaption: String {
        switch self {
        case .period: return "생리 중이에요."
        case .follicularCaution: return "생리가 끝난 직후지만 배란이 앞당겨질 수 있어 주의가 필요한 시기예요."
        case .fertile: return "배란일 앞뒤로 임신 가능성이 가장 높은 며칠이에요."
        case .lutealLow: return "배란이 끝난 뒤 생리 직전 구간으로, 임신 가능성이 가장 낮은 시기예요."
        case .overdue: return "예정일이 지났어요. 시작하면 바로 기록해 주세요."
        case .unknown: return "기록이 더 쌓이면 구간을 계산해요."
        }
    }
}

private struct PhaseLegend: View {
    private let items: [CyclePhase] = [.period, .follicularCaution, .fertile, .lutealLow]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                ForEach(items, id: \.self) { p in
                    HStack(spacing: 4) {
                        Circle().fill(p.neon.opacity(0.8)).frame(width: 7, height: 7)
                        Text(verbatim: p.title).foregroundStyle(AppTheme.textSecondary)
                    }
                }
            }
            MicroCaption("점선은 예상 · 아래 점: 관계(흰색), PMS 기록(주황) · 날짜를 누르면 그날 기록", color: AppTheme.textTertiary)
        }
        .font(.system(size: 11))
    }
}

// MARK: - 달력

private struct MonthCalendarView: View {
    @Binding var month: Date
    let periods: [CycleCalculator.Period]
    let stats: CycleStats
    let intimacy: Set<Date>
    let pms: Set<Date>
    let onSelect: (Date) -> Void

    private let cal = CycleCalculator.calendar
    private let weekdays = ["일", "월", "화", "수", "목", "금", "토"]

    private var monthStart: Date {
        cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
    }

    private var cells: [Date?] {
        let first = monthStart
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        return Array(repeating: nil, count: lead) + (0..<count).map { CycleCalculator.add($0, to: first) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(monthStart.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "ko_KR"))))
                    .font(.headline)
                Spacer()
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("이전 달")
                Button { month = Date() } label: { Text("오늘").font(.subheadline) }
                Button { shift(1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("다음 달")
            }
            .buttonStyle(.borderless)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(weekdays, id: \.self) { w in
                    Text(w).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, date in
                    if let date {
                        DayCell(date: date,
                                info: CycleCalculator.info(for: date, periods: periods, stats: stats),
                                isToday: cal.isDateInToday(date),
                                intimacy: intimacy.contains(date),
                                pms: pms.contains(date))
                            .contentShape(Rectangle())
                            .onTapGesture { onSelect(date) }
                    } else {
                        Color.clear.frame(height: 42)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func shift(_ n: Int) {
        if let d = cal.date(byAdding: .month, value: n, to: monthStart) {
            withAnimation(.snappy) { month = d }
        }
    }
}

private struct DayCell: View {
    let date: Date
    let info: CycleDayInfo?
    let isToday: Bool
    let intimacy: Bool
    let pms: Bool

    var body: some View {
        let phase = info?.phase ?? .unknown
        let predicted = info?.isPredicted ?? false
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(spacing: 3) {
            Text("\(CycleCalculator.calendar.component(.day, from: date))")
                .font(.callout.monospacedDigit())
                .fontWeight(isToday ? .bold : .regular)
            HStack(spacing: 3) {
                Circle().fill(intimacy ? AppTheme.textPrimary : .clear).frame(width: 4, height: 4)
                Circle().fill(pms ? AppTheme.neonAmber : .clear).frame(width: 4, height: 4)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 42)
        .background {
            if phase.paints {
                if predicted {
                    shape.strokeBorder(phase.neon.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                } else {
                    shape.fill(phase.neon.opacity(0.22))
                }
            }
        }
        .overlay {
            if isToday { shape.strokeBorder(AppTheme.textPrimary, lineWidth: 1.5) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(md(date)), \(phase.title)\(predicted ? " 예상" : "")\(intimacy ? ", 관계" : "")")
    }
}

// MARK: - 기록 행·시트

private struct RecordRow: View {
    let record: CycleRecord
    let cycleLength: Int?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(record.endDate.map { "\(md(record.startDate)) – \(md($0))" } ?? "\(md(record.startDate)) –  진행 중")
                    .font(.body)
                if let n = record.note, !n.isEmpty {
                    Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let c = cycleLength {
                Text("주기 \(c)일")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(CycleCalculator.validRange.contains(c) ? Color.secondary : Color.orange)
            }
        }
        .contentShape(Rectangle())
    }
}

struct PickedDay: Identifiable {
    let date: Date
    var id: Double { date.timeIntervalSince1970 }
}

struct RecordDraft: Identifiable {
    let id = UUID()
    var record: CycleRecord?
    var start: Date
    var hasEnd: Bool
    var end: Date
    var note: String

    init(_ r: CycleRecord?) {
        record = r
        start = r?.startDate ?? CycleCalculator.calendar.startOfDay(for: Date())
        hasEnd = r?.endDate != nil
        end = r?.endDate ?? min(Date(), CycleCalculator.add(4, to: start))
        note = r?.note ?? ""
    }
}

private struct RecordSheet: View {
    @State var draft: RecordDraft
    let onSave: (RecordDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    DatePicker("시작일", selection: $draft.start, in: ...Date(), displayedComponents: .date)
                        .foregroundStyle(AppTheme.textPrimary)
                    Hairline()
                    ToggleRow(title: "끝난 날 기록", isOn: $draft.hasEnd.animation(), tint: AppTheme.neonPink)
                    if draft.hasEnd {
                        DatePicker("끝난 날", selection: $draft.end, in: draft.start...max(draft.start, Date()),
                                   displayedComponents: .date)
                            .foregroundStyle(AppTheme.textPrimary)
                    }
                }
                BentoCard {
                    SectionHeaderRow("메모")
                    FieldBox(placeholder: "선택", text: $draft.note)
                }
            }
            .navigationTitle(draft.record == nil ? "생리 시작" : "기록 수정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { onSave(draft); dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(AppTheme.bgBase)
    }
}

private struct DayLogSheet: View {
    let date: Date
    let existing: CycleDailyLog?
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var intimacy = false
    @State private var pms = 0
    @State private var memo = ""

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    ToggleRow(title: "관계", isOn: $intimacy, tint: AppTheme.neonPink)
                    Hairline()
                    HStack(spacing: 4) {
                        Text(verbatim: "PMS").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                        InfoTooltipButton(term: "PMS")
                    }
                    ChipPicker(options: [0, 1, 2, 3], selection: $pms,
                               title: { ["없음", "약함", "중간", "심함"][$0] }, color: AppTheme.neonAmber)
                }
                BentoCard {
                    SectionHeaderRow("메모")
                    FieldBox(placeholder: "선택", text: $memo)
                }
                if existing != nil {
                    PrimaryActionButton(title: "이 날 기록 지우기", icon: "trash", color: AppTheme.neonCrimson, filled: false) {
                        if let e = existing { ctx.delete(e); try? ctx.save() }
                        dismiss()
                    }
                }
            }
            .navigationTitle(md(date))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { save(); dismiss() }
                }
            }
            .onAppear {
                intimacy = existing?.hadIntimacy ?? false
                pms = existing?.pmsSeverity ?? 0
                memo = existing?.memo ?? ""
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(AppTheme.bgBase)
    }

    private func save() {
        let log = existing ?? {
            let l = CycleDailyLog(date: date)
            ctx.insert(l)
            return l
        }()
        log.hadIntimacy = intimacy
        log.pmsSeverity = pms
        let m = memo.trimmingCharacters(in: .whitespacesAndNewlines)
        log.memo = m.isEmpty ? nil : m
        try? ctx.save()
    }
}

private struct CycleSettingsSheet: View {
    @Bindable var settings: CycleSettings
    let stats: CycleStats
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    StepperRow(title: "기본 주기", value: $settings.defaultCycleLength, range: 21...45, unit: "일")
                    Hairline()
                    StepperRow(title: "기본 생리 기간", value: $settings.defaultPeriodLength, range: 2...10, unit: "일")
                    MicroCaption("기록이 부족할 때만 써요. 기록이 쌓이면 실제 평균으로 계산해요.")
                }
                BentoCard {
                    ToggleRow(title: "21–45일 밖의 주기 제외",
                              caption: stats.excludedCount > 0
                                ? "지금 \(stats.excludedCount)개를 이상치로 보고 계산에서 빼고 있어요. 기록을 빠뜨려서 생긴 긴 주기일 수 있어요."
                                : "기록을 빠뜨려서 생긴 비정상적으로 짧거나 긴 주기를 계산에서 빼요.",
                              isOn: $settings.excludeOutliers, tint: AppTheme.neonPink)
                }
                BentoCard {
                    ToggleRow(title: "전환일 알림", isOn: $settings.notificationsEnabled, tint: AppTheme.neonPink)
                    if settings.notificationsEnabled {
                        Hairline()
                        StepperRow(title: "PMS 알림",
                                   caption: settings.pmsAlertDaysBefore == 0 ? "시작일에 알려요" : "\(settings.pmsAlertDaysBefore)일 전에 알려요",
                                   value: $settings.pmsAlertDaysBefore, range: 0...5, unit: "일 전")
                    }
                    MicroCaption("오전 9시에 알려요: 가임기 고위험 구간 시작, 황체기 저위험 구간 진입, PMS D-\(settings.pmsAlertDaysBefore) 주의, 예상 생리 시작일 D-1. 판정 보류 중에는 가임·저위험 알림을 보내지 않아요.")
                    MicroCaption("잠금화면 프라이버시 보호를 위해 iOS 설정 → 알림 → 미리보기 표시를 '잠금 해제 시'로 설정하세요.",
                                 color: AppTheme.textTertiary)
                }
            }
            .navigationTitle("주기 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(AppTheme.bgBase)
    }
}

// MARK: - 개인 탭 목록에 보이는 요약 줄

struct CycleSummaryRow: View {
    @Query(sort: \CycleRecord.startDate, order: .reverse) private var records: [CycleRecord]
    @Query private var settingsRows: [CycleSettings]

    var body: some View {
        let periods = records.map(\.period)
        let s = settingsRows.first
        let stats = CycleCalculator.stats(periods: periods, defaultCycle: s?.defaultCycleLength ?? 28,
                                          defaultPeriod: s?.defaultPeriodLength ?? 5,
                                          excludeOutliers: s?.excludeOutliers ?? true)
        let info = CycleCalculator.info(for: Date(), periods: periods, stats: stats)
        HStack(spacing: 14) {
            Image(systemName: "circle.circle")
                .font(.title2)
                .foregroundStyle(info?.phase.color ?? .secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("주기 레이더").font(.body.weight(.semibold))
                Text(info.map { "\($0.day)일째 · \($0.phase.title)" } ?? "기록 없음")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
