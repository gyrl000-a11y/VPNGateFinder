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
    @State private var hoverTest = false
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
                ToggleRow(title: "에어 호버 (손 제스처)", caption: "전면 카메라 위 15–35cm에 손을 띄워 조작해요. 적외선이라 깜깜해도 돼요.",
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
                if hoverOn {
                    Hairline()
                    HoverTuningRows()
                }
                Hairline()
                Button { hoverTest = true } label: {
                    BentoRow(icon: "hand.raised", color: AppTheme.neonPink, title: "손 제스처 테스트",
                             caption: "손이 잡히는 거리·좌우 위치·제스처를 실시간으로 확인해요.")
                }
                .buttonStyle(.plain)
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
        .sheet(isPresented: $hoverTest) { HoverTestSheet() }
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        OLEDScroll {
            Text(verbatim: course.title).font(.system(size: 24, weight: .heavy)).foregroundStyle(AppTheme.neonPink)
            MicroCaption(course.caption)
            BentoCard {
                SectionHeaderRow("허공 동작", term: hover ? "에어 호버" : gaze ? "시선 고정" : nil)
                if hover {
                    gestureRow("hand.raised.fill", "손바닥 1.5초 멈춤", course.mode == .solo ? "완전 정지 (HARD STOP)" : "밀착 방어 20초 (사정 방어)")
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
                gestureRow("hand.point.up.left.and.text", "위 왼쪽·오른쪽 모서리 한 곳 2.5초 꾹", "비상 탈출 (세션 끝내기)")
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
            // 자동 시작하지 않음: (i) 설명을 읽는 동안 시작돼 버리던 문제
            PrimaryActionButton(title: "시작", icon: "play.fill", color: AppTheme.neonPink) { start() }
            PrimaryActionButton(title: "닫기", color: AppTheme.textPrimary, filled: false) { dismiss() }
        }
        .presentationBackground(AppTheme.bgBase)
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

/// 에어 호버 확인: 센서가 보는 거리·손 위치·제스처를 그대로 보여 줌 (소리·진동 없음)
struct HoverTestSheet: View {
    @StateObject private var hover = TrueDepthHoverController()
    @Environment(\.dismiss) private var dismiss
    @AppStorage("apex.hover.flip") private var flip = false

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard(accent: hover.handPresent ? AppTheme.neonGreen : nil) {
                    HStack(spacing: 16) {
                        Circle()
                            .fill(hover.handPresent ? AppTheme.neonGreen : AppTheme.bgElevated2)
                            .frame(width: 64, height: 64)
                            .overlay { Image(systemName: "hand.raised.fill").font(.system(size: 26)).foregroundStyle(.black.opacity(hover.handPresent ? 0.8 : 0.3)) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: hover.handPresent ? "손 인식됨" : "손 없음")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(hover.handPresent ? AppTheme.neonGreen : AppTheme.textPrimary)
                            MicroCaption(hover.nearestCM.map { "가장 가까운 물체 \($0)cm" } ?? "60cm 안에 잡히는 게 없어요")
                        }
                    }
                    if let x = hover.handX {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Circle().fill(AppTheme.neonPink).frame(width: 18, height: 18)
                                    .offset(x: (g.size.width - 18) * x)
                            }
                        }
                        .frame(height: 18)
                        MicroCaption("손을 왼쪽에서 오른쪽으로 움직이면 점도 왼쪽에서 오른쪽으로 가야 해요. 반대면 아래 '좌우 반대로'를 켜요.")
                    }
                }
                BentoCard {
                    SectionHeaderRow("마지막 제스처")
                    Text(verbatim: hover.lastGesture.map(Self.name) ?? "아직 없음")
                        .font(AppTheme.metricSmall).foregroundStyle(AppTheme.neonPink)
                    MicroCaption("인식 \(hover.gestureCount)번 · 깊이 프레임 \(hover.frames)개")
                    if hover.frames == 0 && hover.running {
                        MicroCaption("깊이 프레임이 안 들어와요. 앱을 완전히 닫았다가 다시 열어 보세요.", color: AppTheme.neonAmber)
                    }
                    if let e = hover.error { MicroCaption(e, color: AppTheme.neonCrimson) }
                }
                BentoCard {
                    SectionHeaderRow("하는 법", term: "에어 호버")
                    MicroCaption("폰을 세로로 두고 전면 카메라(화면 위쪽) 위 15–35cm에 손바닥을 펴서 대요. 15cm보다 가까우면 센서가 손을 못 봐요.")
                    MicroCaption("시작하고 2초 동안은 얼굴·벽 같은 배경을 익혀요. 손은 그보다 6cm 이상 가까이 대야 잡혀요.")
                    MicroCaption("손바닥 멈춤 = 정지 · 왼쪽→오른쪽 쓸기 = 빠르게 · 오른쪽→왼쪽 쓸기 = 느리게")
                    ToggleRow(title: "좌우 반대로", isOn: $flip, tint: AppTheme.neonPink)
                }
                BentoCard {
                    SectionHeaderRow("민감도", term: "에어 호버")
                    HoverTuningRows()
                    MicroCaption("바꾸면 0.5초 뒤 센서를 다시 켜고 배경을 2초 동안 새로 익혀요.")
                }
            }
            .navigationTitle("손 제스처 테스트")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
        }
        .presentationBackground(AppTheme.bgBase)
        .onAppear { hover.flipped = flip; hover.start() }
        .onDisappear { hover.stop() }
        .onChange(of: flip) { _, f in hover.stop(); hover.flipped = f; hover.start() }
        // 슬라이더를 움직이는 동안은 기다렸다가 멈추면 한 번만 다시 켬
        .task(id: tuning) {
            guard tuning != applied else { return }
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            applied = tuning
            hover.stop(); hover.start()
        }
    }

    @AppStorage(HoverTuning.holdKey) private var hold = 1.5
    @AppStorage(HoverTuning.maxCMKey) private var maxCM = 36.0
    @AppStorage(HoverTuning.swipeKey) private var swipe = 0.35
    @State private var applied = HoverTuning.load()
    private var tuning: HoverTuning { HoverTuning(holdSeconds: hold, maxCM: maxCM, swipeDistance: swipe) }

    static func name(_ g: HoverGesture) -> String {
        switch g {
        case .hold: return "손바닥 멈춤"
        case .swipeRight: return "왼쪽 → 오른쪽"
        case .swipeLeft: return "오른쪽 → 왼쪽"
        }
    }
}

/// 에어 호버 민감도 슬라이더 3개 (APEX 홈·손 제스처 테스트에서 같이 씀)
struct HoverTuningRows: View {
    @AppStorage(HoverTuning.holdKey) private var hold = 1.5
    @AppStorage(HoverTuning.maxCMKey) private var maxCM = 36.0
    @AppStorage(HoverTuning.swipeKey) private var swipe = 0.35

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SliderRow(title: "멈춤 인식 시간", caption: "손바닥을 이만큼 멈춰야 '정지'로 봐요. 짧을수록 빨리 반응하지만 실수도 늘어요.",
                      value: $hold, range: HoverTuning.holdRange, step: 0.1,
                      format: { String(format: "%.1f초", $0) }, tint: AppTheme.neonPink)
            SliderRow(title: "인식 거리", caption: "화면에서 이 거리 안의 손만 잡아요. 멀리서 조작하려면 늘려요.",
                      value: $maxCM, range: HoverTuning.maxCMRange, step: 1,
                      format: { "\(Int($0))cm" }, tint: AppTheme.neonPink)
            SliderRow(title: "쓸기 길이", caption: "작을수록 짧게 쓸어도 빠르게·느리게로 잡아요.",
                      value: $swipe, range: HoverTuning.swipeRange, step: 0.05,
                      format: { "\(Int($0 * 100))%" }, tint: AppTheme.neonPink)
            Button("기본값으로") { hold = 1.5; maxCM = 36; swipe = 0.35 }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.textSecondary)
        }
    }
}
