import Charts
import SwiftData
import SwiftUI

/// CUSTOM LAB: 단계 · 시간 · 템포를 직접 쌓는 타임라인 빌더
struct CustomCourseBuilderView: View {
    let mode: ApexMode
    var editing: CustomCourseModel? = nil
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \CustomCourseModel.updatedAt, order: .reverse) private var saved: [CustomCourseModel]
    @State private var title = ""
    @State private var steps: [CourseStep] = []
    @State private var rules: Set<HardcoreRule> = []
    @State private var loaded = false

    private var total: Int { steps.reduce(0) { $0 + $1.seconds } }

    var body: some View {
        OLEDScroll {
            BentoCard {
                SectionHeaderRow("코스 이름")
                FieldBox(placeholder: "예: 주말 롱런", text: $title)
                MicroCaption("\(mode.title) 코스 · \(steps.count)단계 · 약 \(max(0, total / 60))분 \(total % 60)초")
            }

            if !steps.isEmpty { timelineBar }

            ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                stepCard(i, s)
            }

            BentoCard {
                SectionHeaderRow("단계 추가")
                MicroCaption("누르면 맨 아래에 붙어요. 각 단계의 시간·템포는 추가한 뒤 바꿔요.")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(ApexPhase.allCases) { p in
                        Button { steps.append(CourseStep(p, p.isStop ? 30 : 90)) } label: {
                            HStack(spacing: 6) {
                                Circle().fill(p.color).frame(width: 8, height: 8)
                                Text(verbatim: p.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(AppTheme.textPrimary)
                            .padding(10)
                            .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            BentoCard {
                SectionHeaderRow("하드코어 룰")
                ForEach(HardcoreRule.allCases.filter { $0.modes.contains(mode) }) { r in
                    ToggleRow(title: r.title, caption: r.caption,
                              isOn: Binding(get: { rules.contains(r) }, set: { if $0 { rules.insert(r) } else { rules.remove(r) } }),
                              tint: AppTheme.neonViolet)
                }
            }

            if !saved.filter({ $0.mode == mode.rawValue && $0.id != editing?.id }).isEmpty {
                GroupLabel("저장한 코스")
                ForEach(saved.filter { $0.mode == mode.rawValue && $0.id != editing?.id }) { c in
                    BentoCard {
                        HStack {
                            NavigationLink { CustomCourseBuilderView(mode: mode, editing: c) } label: {
                                BentoRow(icon: "slider.horizontal.3", color: AppTheme.neonViolet,
                                         title: c.title.isEmpty ? "CUSTOM LAB" : c.title,
                                         caption: "\(c.steps.count)단계 · 약 \(c.steps.reduce(0) { $0 + $1.seconds } / 60)분")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .contextMenu {
                        Button("삭제", systemImage: "trash", role: .destructive) { ctx.delete(c); try? ctx.save() }
                    }
                }
            }
        }
        .navigationTitle(editing == nil ? "CUSTOM LAB" : "코스 편집")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            PrimaryActionButton(title: "코스 저장", icon: "square.and.arrow.down", color: AppTheme.neonViolet) { save() }
                .disabled(steps.isEmpty)
                .padding(.horizontal, 16).padding(.bottom, 6)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let e = editing {
                title = e.title
                steps = e.steps
                rules = e.rules
            }
        }
    }

    /// 단계 길이에 비례한 색 띠
    private var timelineBar: some View {
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(steps) { s in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(s.phase.color)
                        .frame(width: max(3, (g.size.width - CGFloat(steps.count) * 2) * CGFloat(s.seconds) / CGFloat(max(total, 1))))
                }
            }
        }
        .frame(height: 14)
    }

    private func stepCard(_ i: Int, _ s: CourseStep) -> some View {
        BentoCard(accent: s.phase.color) {
            HStack {
                Text(verbatim: "\(i + 1). \(s.phase.title)").font(AppTheme.label).foregroundStyle(s.phase.color)
                Spacer()
                Button { move(i, -1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0)
                Button { move(i, 1) } label: { Image(systemName: "arrow.down") }.disabled(i == steps.count - 1)
                Button(role: .destructive) { steps.remove(at: i) } label: { Image(systemName: "trash") }
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.textSecondary)
            MicroCaption(s.phase.caption)
            StepperRow(title: "시간", value: Binding(get: { steps[i].seconds }, set: { steps[i].seconds = $0 }),
                       range: 10...900, step: 10, unit: "초")
            if s.phase.defaultBPM > 0 {
                StepperRow(title: "템포", caption: "1분에 몇 번 움직일지예요.",
                           value: Binding(get: { steps[i].bpm }, set: { steps[i].bpm = $0 }), range: 20...200, step: 5, unit: " BPM")
            }
        }
    }

    private func move(_ i: Int, _ d: Int) {
        let j = i + d
        guard steps.indices.contains(j) else { return }
        steps.swapAt(i, j)
    }

    private func save() {
        let c = editing ?? {
            let n = CustomCourseModel()
            ctx.insert(n)
            return n
        }()
        c.title = title.trimmingCharacters(in: .whitespaces)
        c.mode = mode.rawValue
        c.steps = steps
        c.rules = rules
        c.updatedAt = Date()
        try? ctx.save()
        dismiss()
    }
}

/// 기록 · 분석 (Swift Charts + 쉬운 해설)
struct AnalyticsDashboardView: View {
    @Query(sort: \TrainingSessionRecord.startedAt) private var records: [TrainingSessionRecord]
    @Environment(\.modelContext) private var ctx
    @State private var modeFilter: ApexMode? = nil

    private var shown: [TrainingSessionRecord] {
        records.filter { modeFilter == nil || $0.mode == modeFilter!.rawValue }.suffix(30).map { $0 }
    }

    var body: some View {
        OLEDScroll {
            ChipPicker(options: [nil] + ApexMode.allCases.map(Optional.some), selection: $modeFilter,
                       title: { $0?.title ?? "전체" }, color: AppTheme.neonCyan)
            if shown.isEmpty {
                BentoCard {
                    SectionHeaderRow("아직 기록이 없어요")
                    MicroCaption("세션을 끝내고 '기록 저장'을 누르면 여기에 지속 시간·엣지·템포 변화가 쌓여요.")
                }
            } else {
                summary
                durationChart
                edgeChart
                tempoChart
                recentList
            }
        }
        .navigationTitle("기록 · 분석")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var summary: some View {
        let avgMin = shown.map(\.durationSec).reduce(0, +) / Double(shown.count) / 60
        let avgEdges = Double(shown.map(\.edges).reduce(0, +)) / Double(shown.count)
        let earlyRate = Double(shown.filter { $0.earlyPonr > 0 }.count) / Double(shown.count)
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            metric("세션", "\(shown.count)번", "최근 30번까지 보여요.")
            metric("평균 지속", String(format: "%.1f분", avgMin), "세션 하나를 버틴 평균 시간이에요.")
            metric("평균 엣지", String(format: "%.1f번", avgEdges), "멈추고 버틴 평균 횟수. 5번이 목표예요.")
            metric("이른 PONR", "\(Int(earlyRate * 100))%", "코스 70% 전에 한계가 온 세션 비율. 낮을수록 좋아요.")
        }
    }

    private func metric(_ t: String, _ v: String, _ c: String) -> some View {
        BentoCard {
            Text(verbatim: t).font(.system(size: 13, weight: .bold)).foregroundStyle(AppTheme.textSecondary)
            Text(verbatim: v).font(AppTheme.metricSmall).foregroundStyle(AppTheme.neonCyan)
            MicroCaption(c)
        }
    }

    private var durationChart: some View {
        BentoCard {
            SectionHeaderRow("지속 시간")
            Chart(shown) { r in
                BarMark(x: .value("날짜", r.startedAt, unit: .day), y: .value("분", r.durationSec / 60))
                    .foregroundStyle(r.mode == "partner" ? AppTheme.neonPink : AppTheme.neonCyan)
            }
            .chartYAxisLabel("분")
            .frame(height: 170)
            MicroCaption("막대가 점점 길어지면 오래 버티는 힘이 늘고 있다는 뜻이에요. 분홍은 파트너, 청록은 솔로예요.")
        }
    }

    private var edgeChart: some View {
        BentoCard {
            SectionHeaderRow("엣지 · 이른 PONR", term: "PONR")
            Chart {
                ForEach(shown) { r in
                    LineMark(x: .value("날짜", r.startedAt), y: .value("엣지", r.edges))
                        .foregroundStyle(by: .value("종류", "엣지"))
                    PointMark(x: .value("날짜", r.startedAt), y: .value("엣지", r.edges))
                        .foregroundStyle(by: .value("종류", "엣지"))
                    if r.earlyPonr > 0 {
                        PointMark(x: .value("날짜", r.startedAt), y: .value("이른 PONR", r.earlyPonr))
                            .foregroundStyle(by: .value("종류", "이른 PONR"))
                            .symbol(.cross)
                    }
                }
                RuleMark(y: .value("목표", HardcoreRule.edgesToUnlock))
                    .foregroundStyle(AppTheme.textTertiary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            .chartForegroundStyleScale(["엣지": AppTheme.neonViolet, "이른 PONR": AppTheme.neonCrimson])
            .frame(height: 170)
            MicroCaption("점선(5번)을 넘기면 '5번 버티고 6번째 마무리' 목표를 채운 거예요. 빨간 ×는 너무 일찍 한계가 온 날이에요.")
        }
    }

    private var tempoChart: some View {
        BentoCard {
            SectionHeaderRow("템포", term: "BPM")
            Chart(shown) { r in
                LineMark(x: .value("날짜", r.startedAt), y: .value("평균", r.avgBPM))
                    .foregroundStyle(AppTheme.neonAmber)
                PointMark(x: .value("날짜", r.startedAt), y: .value("최고", r.peakBPM))
                    .foregroundStyle(AppTheme.neonCrimson.opacity(0.7))
            }
            .frame(height: 150)
            MicroCaption("선은 평균 템포, 점은 가장 빨랐던 템포예요. 최고 템포에서도 버틸 수 있으면 조절력이 좋아진 거예요.")
        }
    }

    private var recentList: some View {
        BentoCard {
            SectionHeaderRow("최근 세션")
            ForEach(shown.reversed().prefix(10)) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: r.courseTitle).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                        MicroCaption(r.startedAt.formatted(date: .abbreviated, time: .shortened)
                                     + " · 엣지 \(r.edges) · \(Int(r.durationSec / 60))분" + (r.released ? " · 사정" : ""))
                    }
                    Spacer()
                    StatusPill(text: r.mode == "partner" ? "파트너" : "솔로", color: r.mode == "partner" ? AppTheme.neonPink : AppTheme.neonCyan)
                }
                .contextMenu {
                    Button("삭제", systemImage: "trash", role: .destructive) { ctx.delete(r); try? ctx.save() }
                }
            }
        }
    }
}
