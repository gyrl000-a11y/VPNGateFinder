import SwiftData
import SwiftUI

/// APEX CONTROL 첫 화면: 모드 · 코스 · 하드코어 룰 · 핸즈프리 센서 → 브리핑 → 세션
struct ApexHomeView: View {
    @Query(sort: \CustomCourseModel.updatedAt, order: .reverse) private var custom: [CustomCourseModel]
    @Query(sort: \TrainingSessionRecord.startedAt, order: .reverse) private var records: [TrainingSessionRecord]

    @AppStorage("apex.mode") private var modeRaw = ApexMode.solo.rawValue
    @AppStorage("apex.course") private var courseID = ProtocolPresets.solo[0].id
    @AppStorage("apex.rules") private var rulesRaw = ""
    @AppStorage("apex.hover") private var hoverOn = true
    @AppStorage("apex.cadence") private var cadenceOn = false
    @AppStorage("apex.gaze") private var gazeOn = false
    @AppStorage("apex.hover.flip") private var flip = false
    @AppStorage("apex.captions") private var partnerCaptions = true
    @AppStorage("apex.dim") private var dim = 0.85
    @AppStorage("apex.linkLibido") private var linkLibido = true

    @State private var briefing = false
    @State private var session: ApexCourse?
    @State private var rules: Set<HardcoreRule> = []

    private var mode: ApexMode { ApexMode(rawValue: modeRaw) ?? .solo }

    private var courses: [ApexCourse] {
        ProtocolPresets.courses(for: mode) + custom.filter { $0.mode == mode.rawValue }.map { c in
            ApexCourse(id: c.id.uuidString, title: c.title.isEmpty ? "CUSTOM LAB" : c.title, subtitle: "직접 만든 코스",
                       caption: "\(c.steps.count)단계 · 약 \(max(1, c.steps.reduce(0) { $0 + $1.seconds } / 60))분",
                       mode: mode, steps: c.steps, rules: c.rules)
        }
    }

    private var selected: ApexCourse? { courses.first { $0.id == courseID } ?? courses.first }

    var body: some View {
        OLEDScroll {
            HStack(spacing: 8) {
                StatusPill(text: "무음 · 무진동", color: AppTheme.neonPink, icon: "speaker.slash.fill")
                StatusPill(text: "120fps", color: AppTheme.neonViolet)
                Spacer()
            }
            MicroCaption("소리와 진동을 전혀 쓰지 않고 화면 도형·색·빛으로만 템포와 멈출 때를 알려 줘요. 깜깜한 방에서도 손을 화면 위에 띄워 조작해요.")

            BentoCard {
                SectionHeaderRow("모드")
                ChipPicker(options: ApexMode.allCases, selection: Binding(get: { mode }, set: { m in
                    modeRaw = m.rawValue
                    if let first = ProtocolPresets.courses(for: m).first { select(first) }
                }), title: { $0.title }, color: AppTheme.neonPink)
                MicroCaption(mode.caption)
            }

            GroupLabel("코스")
            ForEach(courses) { c in
                Button { select(c) } label: { courseCard(c, on: c.id == selected?.id) }
                    .buttonStyle(.plain)
            }
            NavigationLink { CustomCourseBuilderView(mode: mode) } label: {
                BentoCard {
                    BentoRow(icon: "slider.horizontal.3", color: AppTheme.neonViolet, title: "CUSTOM LAB",
                             caption: "단계·시간·템포를 직접 쌓아 나만의 코스를 만들어요.")
                }
            }
            .buttonStyle(.plain)

            GroupLabel("하드코어 룰")
            BentoCard {
                ForEach(HardcoreRule.allCases.filter { $0.modes.contains(mode) }) { r in
                    ToggleRow(title: r.title, caption: r.caption,
                              isOn: Binding(get: { rules.contains(r) }, set: { on in
                                  if on { rules.insert(r) } else { rules.remove(r) }
                                  rulesRaw = rules.map(\.rawValue).sorted().joined(separator: ",")
                              }), tint: AppTheme.neonPink)
                    if r != HardcoreRule.allCases.filter({ $0.modes.contains(mode) }).last { Hairline() }
                }
            }

            GroupLabel("암실 핸즈프리")
            BentoCard {
                ToggleRow(title: "에어 호버 (손 제스처)", caption: "전면 카메라 위 8–25cm에 손을 띄워 조작해요. 적외선이라 깜깜해도 돼요.",
                          term: "에어 호버", isOn: Binding(get: { hoverOn }, set: { hoverOn = $0; if $0 { gazeOn = false } }),
                          tint: AppTheme.neonPink)
                if !TrueDepthHoverController.isSupported {
                    MicroCaption("이 기기에서는 TrueDepth 카메라를 쓸 수 없어요.", color: AppTheme.neonAmber)
                }
                Hairline()
                ToggleRow(title: "매트리스 리듬 감시", caption: "폰을 침대 위에 두면 흔들림으로 실제 속도를 재서 너무 빠르면 화면 테두리로 알려요.",
                          term: "매트리스 리듬 감시", isOn: $cadenceOn, tint: AppTheme.neonPink)
                Hairline()
                ToggleRow(title: "시선 고정", caption: "화면 위쪽 왼쪽·오른쪽 모서리를 1.5초 바라보면 동작해요. 에어 호버와 같이 쓸 수 없어요.",
                          term: "시선 고정", isOn: Binding(get: { gazeOn }, set: { gazeOn = $0; if $0 { hoverOn = false } }),
                          tint: AppTheme.neonPink)
                Hairline()
                ToggleRow(title: "좌우 반대로", caption: "스와이프·시선 방향이 거꾸로 잡히면 켜요.", isOn: $flip, tint: AppTheme.neonPink)
            }

            if mode == .partner {
                BentoCard {
                    SectionHeaderRow("파트너 화면", term: "1-nit 디머")
                    ToggleRow(title: "쉬운 동작 소자막 켜기", caption: "아주 어두운 글씨로 지금 할 동작을 짧게 보여 줘요.",
                              isOn: $partnerCaptions, tint: AppTheme.neonPink)
                    SliderRow(title: "어둡게", caption: "높을수록 화면이 거의 꺼진 것처럼 어두워져요 (최대 96%).",
                              value: $dim, range: 0...0.96, step: 0.01, format: { "\(Int($0 * 100))%" }, tint: AppTheme.neonPink)
                }
            }

            BentoCard {
                ToggleRow(title: "컨디션 기록에도 남기기", caption: "세션이 끝나면 컨디션(리비도) 기록에 솔로·관계로 자동 추가해요.",
                          isOn: $linkLibido, tint: AppTheme.neonPink)
            }

            NavigationLink { AnalyticsDashboardView() } label: {
                BentoCard {
                    BentoRow(icon: "chart.bar.xaxis", color: AppTheme.neonCyan, title: "기록 · 분석",
                             caption: records.isEmpty ? "세션을 하면 지속 시간·엣지·템포 변화가 쌓여요."
                                 : "세션 \(records.count)번 · 최근 \(records.first.map { Int($0.durationSec / 60) } ?? 0)분")
                }
            }
            .buttonStyle(.plain)
        }
        .navigationTitle("APEX CONTROL")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            PrimaryActionButton(title: "시작", icon: "play.fill", color: AppTheme.neonPink) { briefing = true }
                .disabled(selected == nil)
                .padding(.horizontal, 16).padding(.bottom, 6)
        }
        .sheet(isPresented: $briefing) {
            if let c = selected {
                PreSessionBriefingSheet(course: c, rules: rules, hover: hoverOn, gaze: gazeOn) {
                    briefing = false
                    session = c
                }
            }
        }
        .fullScreenCover(item: $session) { c in
            ApexSessionContainer(course: c, rules: rules,
                                 options: .init(hover: hoverOn, cadence: cadenceOn, gaze: gazeOn,
                                                captions: partnerCaptions, dim: dim, linkLibido: linkLibido))
        }
        .onAppear {
            rules = Set(rulesRaw.split(separator: ",").compactMap { HardcoreRule(rawValue: String($0)) })
            if rulesRaw.isEmpty, let c = selected { rules = c.rules }
        }
    }

    private func select(_ c: ApexCourse) {
        courseID = c.id
        rules = c.rules
        rulesRaw = rules.map(\.rawValue).sorted().joined(separator: ",")
    }

    private func courseCard(_ c: ApexCourse, on: Bool) -> some View {
        BentoCard(accent: on ? AppTheme.neonPink : nil) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: c.title).font(.system(size: 16, weight: .heavy)).foregroundStyle(on ? AppTheme.neonPink : AppTheme.textPrimary)
                    Text(verbatim: c.subtitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.textSecondary)
                }
                Spacer()
                StatusPill(text: "\(max(1, c.totalSeconds / 60))분", color: on ? AppTheme.neonPink : AppTheme.textTertiary)
            }
            MicroCaption(c.caption)
            if !c.rules.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(c.rules.sorted { $0.rawValue < $1.rawValue }) { r in
                            StatusPill(text: r.title, color: AppTheme.neonViolet)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// 시작 전 3초 요약: 지금 코스에서 쓸 허공 동작
struct PreSessionBriefingSheet: View {
    let course: ApexCourse
    let rules: Set<HardcoreRule>
    let hover: Bool
    let gaze: Bool
    let start: () -> Void
    @State private var count = 3

    var body: some View {
        OLEDScroll {
            Text(verbatim: course.title).font(.system(size: 24, weight: .heavy)).foregroundStyle(AppTheme.neonPink)
            MicroCaption(course.caption)
            BentoCard {
                SectionHeaderRow("허공 동작", term: hover ? "에어 호버" : "시선 고정")
                if hover {
                    gestureRow("hand.raised.fill", "손바닥 0.8초 멈춤", course.mode == .solo ? "완전 정지 (HARD STOP)" : "밀착 방어 20초 (사정 방어)")
                    gestureRow("arrow.right", "왼쪽 → 오른쪽", course.mode == .solo ? "템포 +15" : "절정 고정 (지금 속도 유지)")
                    gestureRow("arrow.left", "오른쪽 → 왼쪽", course.mode == .solo ? "템포 −15" : "여운 글라이드 (45–60초)")
                } else if gaze {
                    gestureRow("eye", "왼쪽 위 1.5초 응시", "밀착 방어")
                    gestureRow("eye", "오른쪽 위 1.5초 응시", "절정 고정")
                } else {
                    MicroCaption("허공 조작을 꺼 두었어요. 화면 아래 PONR 패드만 써요.")
                }
                if course.mode == .solo {
                    gestureRow("hand.tap.fill", "화면 아래 아무 데나 꾹", "PONR 패드: 사정 임박 → 바로 정지")
                }
                gestureRow("hand.point.up.left.and.text", "위 양쪽 모서리 두 손가락 5초", "비상 탈출 (세션 끝내기)")
            }
            if !rules.isEmpty {
                BentoCard {
                    SectionHeaderRow("켜진 룰")
                    ForEach(rules.sorted { $0.rawValue < $1.rawValue }) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: r.title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                            MicroCaption(r.caption)
                        }
                    }
                }
            }
            PrimaryActionButton(title: count > 0 ? "\(count)초 뒤 시작" : "시작", icon: "play.fill", color: AppTheme.neonPink) { start() }
        }
        .presentationBackground(AppTheme.bgBase)
        .task {
            while count > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }   // 시트를 닫으면 시작하지 않음
                count -= 1
            }
            start()
        }
    }

    private func gestureRow(_ icon: String, _ what: String, _ does: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(AppTheme.neonPink).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: what).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                MicroCaption(does)
            }
        }
    }
}
