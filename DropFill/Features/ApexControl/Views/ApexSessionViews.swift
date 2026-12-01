import SwiftData
import SwiftUI
import UIKit

/// 세션 전체 화면: 엔진 + 센서를 묶고, 솔로/파트너 화면과 끝난 뒤 요약을 보여 줌
struct ApexSessionContainer: View {
    struct Options {
        var hover: Bool
        var cadence: Bool
        var gaze: Bool
        var captions: Bool
        var dim: Double
        var linkLibido: Bool
    }

    let options: Options
    @StateObject private var engine: ApexSessionEngine
    @StateObject private var hover = TrueDepthHoverController()
    @StateObject private var cadence = MattressCadenceMonitor()
    @StateObject private var gaze = GazeDwellController()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var summary = false

    init(course: ApexCourse, rules: Set<HardcoreRule>, options: Options) {
        self.options = options
        _engine = StateObject(wrappedValue: ApexSessionEngine(course: course, rules: rules, cadenceOn: options.cadence))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if engine.mode == .solo {
                SoloSessionView(engine: engine, handPresent: hover.handPresent, gazeZone: gaze.zone)
            } else {
                PartnerAmbientView(engine: engine, captions: options.captions, dim: options.dim, handPresent: hover.handPresent)
            }
            BezelFlashView(flash: engine.flash)
            EmergencyExitCorners { endSession() }
            if let n = engine.notice {
                VStack {
                    Text(verbatim: n)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(engine.phase.color.opacity(engine.mode == .partner ? 0.6 : 1))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Color.white.opacity(0.06), in: .capsule)
                        .padding(.top, 70)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            // 앱 전환기·백그라운드에서는 완전히 검게
            if phase != .active { Color.black.ignoresSafeArea() }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .animation(.easeOut(duration: 0.2), value: engine.notice)
        .onAppear(perform: begin)
        .onDisappear(perform: shutdown)
        .onChange(of: engine.finished) { _, done in if done { endSession() } }
        .sheet(isPresented: $summary, onDismiss: { dismiss() }) {
            ApexSummarySheet(engine: engine, linkLibido: options.linkLibido) { summary = false }
        }
    }

    private func begin() {
        UIApplication.shared.isIdleTimerDisabled = true
        if options.hover && !options.gaze {
            hover.onGesture = { g in
                switch g {
                case .hold: engine.handle(.hold)
                case .swipeRight: engine.handle(.swipeRight)
                case .swipeLeft: engine.handle(.swipeLeft)
                }
            }
            hover.start()
        }
        if options.gaze {
            gaze.onDwell = { z in
                if z == .topLeft { engine.handle(.gazeLeft) } else if z == .topRight { engine.handle(.gazeRight) }
            }
            gaze.begin()
        }
        if options.cadence {
            cadence.onCadence = { bpm in engine.cadence(bpm) }
            cadence.start()
        }
        engine.start()
    }

    private func shutdown() {
        engine.stop()
        hover.stop()
        cadence.stop()
        gaze.end()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func endSession() {
        guard !summary else { return }
        engine.stop()
        hover.stop()
        cadence.stop()
        gaze.end()
        summary = true
    }
}

/// 솔로: 위 18% HUD + 소자막 / 가운데 47% 모션·호흡 링 / 아래 35% 블라인드 PONR 패드
struct SoloSessionView: View {
    let engine: ApexSessionEngine
    let handPresent: Bool
    let gazeZone: GazeDwellDetector.Zone
    @State private var pressing = false

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                hud.frame(height: g.size.height * 0.18)
                MotionStage(engine: engine).frame(height: g.size.height * 0.47)
                ponrPad.frame(height: g.size.height * 0.35)
            }
        }
    }

    private var hud: some View {
        let c = engine.phase.color
        let blind = engine.rules.contains(.blindClock)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: engine.phase.title).font(.system(size: 24, weight: .heavy)).foregroundStyle(c)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if engine.isSighStep { StatusPill(text: "한숨 필수", color: AppTheme.neonCyan) }
                Spacer()
                if handPresent {
                    Image(systemName: "hand.raised.fill").foregroundStyle(c.opacity(0.8)).accessibilityLabel("손 인식됨")
                }
                if gazeZone != .none {
                    Image(systemName: "eye.fill").foregroundStyle(c.opacity(0.8))
                }
            }
            Text(verbatim: engine.phase.caption)
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if engine.targetBPM > 0 { StatusPill(text: "\(engine.targetBPM) BPM", color: c) }
                if let m = engine.measuredBPM { StatusPill(text: "실측 \(m)", color: AppTheme.textSecondary) }
                StatusPill(text: "엣지 \(engine.edges)" + (engine.rules.contains(.lockoutNEdges) ? "/\(HardcoreRule.edgesToUnlock)" : ""),
                           color: AppTheme.neonViolet)
                Spacer()
                if !blind {
                    Text(verbatim: "\(Self.clock(engine.stepRemaining)) · \(Self.clock(engine.elapsed))")
                        .font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(AppTheme.textSecondary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }

    /// 보지 않고 아무 데나 꾹 누르는 넓은 영역
    private var ponrPad: some View {
        let c = AppTheme.neonCrimson
        return RoundedRectangle(cornerRadius: 28)
            .fill(c.opacity(pressing ? 0.28 : 0.10))
            .overlay {
                RoundedRectangle(cornerRadius: 28).strokeBorder(c.opacity(0.5), lineWidth: 2)
            }
            .overlay {
                VStack(spacing: 6) {
                    Text(verbatim: "PONR").font(.system(size: 30, weight: .heavy)).foregroundStyle(c)
                    Text(verbatim: "사정 임박 · 아무 데나 꾹 누르기").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(c.opacity(0.8))
                    Text(verbatim: "위 모서리 한 곳을 2.5초 꾹 = 끝내기").font(.system(size: 11))
                        .foregroundStyle(AppTheme.textTertiary)
                }
            }
            .padding(14)
            .contentShape(.rect)
            .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 80) {
                engine.handle(.ponr)
            } onPressingChanged: { p in
                pressing = p
            }
            .accessibilityElement()
            .accessibilityLabel("PONR 패드: 사정 임박")
            .accessibilityAddTraits(.isButton)
    }

    static func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
}

/// 파트너: 트루 블랙 + 디머 + 선택적 저휘도 소자막. 화면을 톡 누르면 조작 막대가 잠깐 나옴
struct PartnerAmbientView: View {
    let engine: ApexSessionEngine
    let captions: Bool
    @State var dim: Double
    let handPresent: Bool
    @State private var controls = false
    @State private var hideTask: Task<Void, Never>?

    init(engine: ApexSessionEngine, captions: Bool, dim: Double, handPresent: Bool) {
        self.engine = engine
        self.captions = captions
        _dim = State(initialValue: dim)
        self.handPresent = handPresent
    }

    var body: some View {
        ZStack {
            MotionStage(engine: engine, brightness: 0.8)
                .padding(.vertical, 120)
            if captions {
                VStack(spacing: 6) {
                    Spacer()
                    Text(verbatim: engine.phase.title).font(.system(size: 20, weight: .bold))
                        .foregroundStyle(engine.phase.color.opacity(0.7))
                    Text(verbatim: engine.phase.shortCaption).font(.system(size: 15))
                        .foregroundStyle(engine.phase.color.opacity(0.5))
                    if engine.targetBPM > 0 {
                        Text(verbatim: "\(engine.targetBPM) BPM").font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(AppTheme.textTertiary.opacity(0.6))
                    }
                }
                .padding(.bottom, 60)
            }
            // 1-nit 디머: 위에 검은 막을 깔아 밝기를 0~96% 줄임
            Color.black.opacity(dim).ignoresSafeArea().allowsHitTesting(false)
            if controls { controlBar }
        }
        .contentShape(.rect)
        .onTapGesture { showControls() }
    }

    private var controlBar: some View {
        VStack {
            Spacer()
            VStack(spacing: 12) {
                SliderRow(title: "어둡게", value: $dim, range: 0...0.96, step: 0.01,
                          format: { "\(Int($0 * 100))%" }, tint: AppTheme.neonPink)
                HStack(spacing: 10) {
                    PrimaryActionButton(title: "밀착 방어", color: Color(hex: 0x60A5FA), filled: false) { engine.handle(.hold); showControls() }
                    PrimaryActionButton(title: "절정 고정", color: AppTheme.neonPink, filled: false) { engine.handle(.swipeRight); showControls() }
                }
                PrimaryActionButton(title: "파트너 절정 완료", icon: "checkmark", color: AppTheme.neonGreen, filled: false) {
                    engine.handle(.partnerClimaxDone)
                    showControls()
                }
                MicroCaption("화면을 다시 누르지 않으면 4초 뒤 사라져요. 끝내려면 위 왼쪽이나 오른쪽 모서리를 2.5초 꾹 눌러요.")
            }
            .padding(16)
            .background(AppTheme.bgElevated.opacity(0.95), in: .rect(cornerRadius: 22))
            .padding(12)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func showControls() {
        withAnimation(.snappy) { controls = true }
        hideTask?.cancel()
        hideTask = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            withAnimation(.snappy) { controls = false }
        }
    }
}

/// 비상 탈출: 화면 위 왼쪽이나 오른쪽 모서리 한 곳을 한 손가락으로 2.5초 누르기 (두 손가락 5초는 번거로워서 바꿈)
struct EmergencyExitCorners: View {
    static let holdSeconds = 2.5
    let exit: () -> Void
    @State private var left = false
    @State private var right = false
    @State private var progress = 0.0
    @State private var timer: Task<Void, Never>?

    var body: some View {
        VStack {
            HStack {
                corner($left)
                Spacer()
                corner($right)
            }
            Spacer()
        }
        .ignoresSafeArea()
        .onChange(of: left || right) { _, pressed in pressed ? arm() : disarm() }
    }

    private func corner(_ pressed: Binding<Bool>) -> some View {
        ZStack {
            Color.white.opacity(0.001)
            if progress > 0 {
                Circle().trim(from: 0, to: progress)
                    .stroke(AppTheme.neonCrimson.opacity(0.8), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 44, height: 44)
            }
        }
        .frame(width: 96, height: 110)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !pressed.wrappedValue { pressed.wrappedValue = true } }
            .onEnded { _ in pressed.wrappedValue = false })
        .accessibilityHidden(true)
    }

    private func arm() {
        timer?.cancel()
        timer = Task {
            let start = Date()
            while !Task.isCancelled {
                let p = Date().timeIntervalSince(start) / Self.holdSeconds
                progress = min(1, p)
                if p >= 1 { exit(); progress = 0; return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func disarm() {
        timer?.cancel()
        timer = nil
        progress = 0
    }
}

/// 세션 요약 + 저장 (+ 컨디션 기록 연동)
struct ApexSummarySheet: View {
    let engine: ApexSessionEngine
    let linkLibido: Bool
    let close: () -> Void
    @Environment(\.modelContext) private var ctx
    @State private var released = false
    @State private var note = ""
    @State private var saved = false

    var body: some View {
        NavigationStack {
            OLEDScroll {
                HStack(spacing: 16) {
                    MetricRing(progress: engine.progress, value: SoloSessionView.clock(engine.elapsed), label: "지속 시간",
                               color: AppTheme.neonPink, size: 118)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: engine.course.title).font(AppTheme.cardTitle).foregroundStyle(AppTheme.textPrimary)
                        StatusPill(text: engine.finished ? "코스 완주" : "중간에 끝냄",
                                   color: engine.finished ? AppTheme.neonGreen : AppTheme.neonAmber)
                    }
                }
                BentoCard {
                    ValueRow(title: "엣지 (버틴 횟수)", value: "\(engine.edges)번", caption: "사정 직전에서 멈추고 버틴 횟수예요. 많을수록 좋아요.")
                    Hairline()
                    ValueRow(title: "정지 · 밀착 방어", value: "\(engine.hardStops)번")
                    Hairline()
                    ValueRow(title: "PONR 패드", value: "\(engine.ponrTaps)번", caption: "사정이 임박해서 누른 횟수예요.")
                    if engine.earlyPonr > 0 {
                        Hairline()
                        ValueRow(title: "이른 PONR", value: "\(engine.earlyPonr)번", caption: "코스 70% 전에 한계가 온 횟수예요. 줄이는 게 목표예요.",
                                 valueColor: AppTheme.neonCrimson)
                    }
                    Hairline()
                    ValueRow(title: "평균 · 최고 템포", value: "\(Int(engine.averageBPM)) · \(Int(engine.peakBPM)) BPM")
                    if engine.cadenceOn {
                        Hairline()
                        ValueRow(title: "AUTO-BRAKE · 흔들림 교정", value: "\(engine.autoBrakes) · \(engine.driftCorrections)번",
                                 caption: "너무 빨라져서 경고가 뜬 횟수 · 절정 고정 중 속도가 흔들린 횟수예요.")
                    }
                }
                BentoCard {
                    ToggleRow(title: engine.mode == .solo ? "사정했어요" : "관계 중 사정했어요", isOn: $released, tint: AppTheme.neonPink)
                    FieldBox(placeholder: "메모 (선택)", text: $note, lines: 1...4)
                    if linkLibido {
                        MicroCaption("저장하면 컨디션 기록에도 \(engine.mode == .solo ? (released ? "솔로" : "엣징(비사정)") : "관계")로 남아요.")
                    }
                }
                PrimaryActionButton(title: saved ? "저장했어요" : "기록 저장", icon: "checkmark", color: AppTheme.neonPink) { save() }
                    .disabled(saved)
                PrimaryActionButton(title: "닫기", color: AppTheme.textPrimary, filled: false) { close() }
            }
            .navigationTitle("세션 요약")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationBackground(AppTheme.bgBase)
        .interactiveDismissDisabled(!saved)
    }

    private func save() {
        ctx.insert(engine.record(released: released, note: note))
        try? ctx.save()
        if linkLibido {
            let kind: LibidoLog.Kind = engine.mode == .partner ? .partnerIntimacy : (released ? .soloRelease : .soloEdgingOnly)
            LibidoQuickLog.record(type: kind, released: released, context: ctx)
        }
        saved = true
        close()
    }
}
