import SwiftData
import SwiftUI

extension CyclePhase {
    /// 다크 OLED 화면용 네온 색
    var neon: Color {
        switch self {
        case .period: return AppTheme.neonPink
        case .follicularCaution: return AppTheme.neonAmber
        case .fertile: return AppTheme.neonCrimson
        case .lutealLow: return AppTheme.neonGreen
        case .overdue: return AppTheme.neonAmber
        case .unknown: return AppTheme.textTertiary
        }
    }
}

/// 개인 탭: 잠금 뒤에 있는 개인 기능 모음 (다크 OLED 벤토)
struct PrivateHubView: View {
    private let lock = PrivacyLock.shared

    var body: some View {
        if let container = PrivateStore.container {
            NavigationStack {
                PrivateHubContent()
            }
            .modelContainer(container)
            .onAppear { VaultIntake.connect(container) }
        } else {
            ContentUnavailableView("저장소를 열 수 없어요", systemImage: "exclamationmark.triangle",
                                   description: Text(verbatim: "기기 잠금을 푼 상태에서 앱을 다시 열어 주세요."))
                .background(AppTheme.bgBase)
        }
    }
}

private struct PrivateHubContent: View {
    private let lock = PrivacyLock.shared
    @Query(sort: \CycleRecord.startDate, order: .reverse) private var records: [CycleRecord]
    @Query private var cycleSettings: [CycleSettings]
    @Query private var logs: [LibidoLog]
    @Query private var energy: [EnergySaveConfig]
    @Query(sort: \PFMTSessionLog.date, order: .reverse) private var kegel: [PFMTSessionLog]
    @Query private var trainer: [TrainerSettings]
    @Query private var clips: [MediaClip]
    @Query private var media: [VaultMediaItem]
    @Query(sort: \TrainingSessionRecord.startedAt, order: .reverse) private var apex: [TrainingSessionRecord]
    @State private var glossary = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        let periods = records.map(\.period)
        let cs = cycleSettings.first
        let stats = CycleCalculator.stats(periods: periods, defaultCycle: cs?.defaultCycleLength ?? 28,
                                          defaultPeriod: cs?.defaultPeriodLength ?? 5,
                                          excludeOutliers: cs?.excludeOutliers ?? true)
        let info = CycleCalculator.info(for: Date(), periods: periods, stats: stats)
        let next = CycleCalculator.nextPeriodStart(periods: periods, stats: stats)
        let libido = LibidoStateEngine.evaluate(
            LibidoQuickLog.input(logs: logs, records: records, cycleSettings: cs, config: energy.first))

        OLEDScroll {
            HStack {
                Spacer()
                if let info, !periods.isEmpty {
                    StatusPill(text: info.phase.title + (stats.withheld ? "" : " · 신뢰도 \(stats.confidence)%"),
                               color: info.phase.neon, dot: true)
                } else {
                    StatusPill(text: "주기 기록 없음", color: AppTheme.textTertiary, dot: true)
                }
            }

            NavigationLink { CycleDashboardView() } label: {
                heroCard(info: info, next: next, avgCycle: stats.avgCycle, libido: libido)
            }
            .buttonStyle(.plain)

            LazyVGrid(columns: columns, spacing: 12) {
                NavigationLink { ApexHomeView() } label: {
                    HubTile(icon: "circle.circle", color: AppTheme.neonPink, badge: "120fps 무음",
                            title: "APEX CONTROL", value: apex.first.map { $0.mode == "partner" ? "실전 · 파트너" : "실전 · 솔로" } ?? "실전 · 솔로",
                            caption: "암실 허공 제스처와 120fps 시각 도형으로 템포·사정 조절")
                }
                NavigationLink { TrainerDashboardView() } label: {
                    HubTile(icon: "waveform.path", color: AppTheme.neonCyan,
                            badge: "\(trainer.first?.currentProgramWeek ?? 1)주차",
                            title: "케겔 · 역케겔", value: "오늘 \(todayKegel)/\(dailyTarget)",
                            caption: "조이기 후 힘 빼기(이완)까지 에어팟 저음·진동 가이드")
                }
                NavigationLink { SoftLockGate { StealthBrowserView() } } label: {
                    HubTile(icon: "globe", color: AppTheme.neonGreen, badge: "VPN TOP 5",
                            title: "스텔스 브라우저", value: "Google 시작",
                            caption: "광고 차단 · 빠른 VPN 추천 · 영상 감지 후 금고 저장")
                }
                NavigationLink { SoftLockGate { VaultListView() } } label: {
                    HubTile(icon: "play.fill", color: AppTheme.neonAmber,
                            badge: VaultDownloader.shared.unseenFinished > 0 ? "새 영상 \(VaultDownloader.shared.unseenFinished)" : "릴스 피드",
                            title: "미디어 금고", value: "\(clips.count) 클립",
                            caption: media.isEmpty ? "저장한 영상이 아직 없어요" : "영상 \(media.count)개 · 자주 본 구간 히트맵 · 세로 스와이프")
                }
            }
            .buttonStyle(.plain)

            GroupLabel("컨디션 · 루틴")
            BentoCard {
                NavigationLink { LibidoSyncDashboardView() } label: {
                    BentoRow(icon: libido.state.symbol, color: AppTheme.neonAmber, title: "컨디션 · 에너지 비축",
                             caption: "비축 시간 · 실전 피크 · 솔로 기록", value: libido.state.title)
                }
                Hairline()
                NavigationLink { SoftLockGate { ChallengeCardView() } } label: {
                    BentoRow(icon: "dice", color: AppTheme.neonViolet, title: "오늘의 챌린지",
                             caption: "큐레이션 믹스 · 리듬 완주 · 감각 리셋")
                }
                Hairline()
                NavigationLink { PacerLauncher() } label: {
                    BentoRow(icon: "metronome", color: AppTheme.neonCyan, title: "리듬 페이스 메이커",
                             caption: "점진 가속 · 파도 · 랜덤 · 임계점 브레이크")
                }
            }
            .buttonStyle(.plain)

            MicroCaption("개인 탭의 기록과 영상은 이 기기 안에만 저장되고 iCloud 백업에서도 빠져요. 앱을 나가면 다시 잠겨요. 백업은 설정 탭에서 해요.",
                         color: AppTheme.textTertiary)
        }
        .navigationTitle("개인")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { glossary = true } label: { Image(systemName: "questionmark.circle") }
                    .accessibilityLabel("용어 미니 사전")
            }
            if lock.lockEnabled {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { lock.lock() } label: { Image(systemName: "lock") }
                        .accessibilityLabel("지금 잠그기")
                }
            }
        }
        .sheet(isPresented: $glossary) { TechniqueGlossarySheet() }
    }

    private var todayKegel: Int {
        kegel.filter { Calendar.current.isDateInToday($0.date) && $0.completed }.count
    }

    /// "5시간 20분 남음" / "곧 끝나요"
    nonisolated static func remaining(until end: Date, now: Date) -> String {
        let m = Int(end.timeIntervalSince(now) / 60)
        if m <= 0 { return "곧 끝나요" }
        return m >= 60 ? "\(m / 60)시간 \(m % 60)분 남음" : "\(m)분 남음"
    }

    private var dailyTarget: Int { max(1, trainer.first?.dailyReminderHours.count ?? 3) }

    private func heroCard(info: CycleDayInfo?, next: Date?, avgCycle: Int, libido: LibidoStateEngine.Result) -> some View {
        let target = Double(energy.first?.targetSaveHours ?? 48)
        let saved = libido.hoursSaved ?? 0
        let days = next.map { CycleCalculator.days(from: Calendar.current.startOfDay(for: Date()), to: $0) }
        let ringValue: String = {
            guard let days else { return "–" }
            return days > 0 ? "D-\(days)" : days == 0 ? "D-Day" : "D+\(-days)"
        }()
        let ringProgress = info.map { Double($0.day) / Double(max(avgCycle, 1)) } ?? 0
        let ringColor = info?.phase.neon ?? AppTheme.textTertiary

        return BentoCard {
            HStack(alignment: .center, spacing: 18) {
                MetricRing(progress: ringProgress, value: ringValue,
                           label: days == nil ? "기록 필요" : "생리 예정", color: ringColor, size: 128)
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: "에너지 비축 · 컨디션")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(AppTheme.textSecondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: libido.hoursSaved == nil ? "–" : "\(Int(saved))h")
                            .font(AppTheme.metric).foregroundStyle(AppTheme.textPrimary)
                        Text(verbatim: "/ \(Int(target))h 목표")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.textSecondary)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule()
                                .fill(LinearGradient(colors: [AppTheme.neonAmber, AppTheme.neonGreen],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: g.size.width * min(1, saved / max(target, 1)))
                        }
                    }
                    .frame(height: 8)
                    if let ends = libido.recoveryEnds {
                        // 1분마다 남은 시간 갱신
                        TimelineView(.periodic(from: .now, by: 60)) { ctx in
                            StatusPill(text: "관계 후 회복 · " + Self.remaining(until: ends, now: ctx.date),
                                       color: AppTheme.neonPink, icon: "bed.double")
                        }
                    }
                    MicroCaption(libido.reason.isEmpty ? libido.state.detail : libido.reason)
                        .lineLimit(3)
                }
            }
        }
    }
}

/// 페이스 메이커는 전체 화면으로 띄움
private struct PacerLauncher: View {
    @State private var open = false
    @State private var preset = RhythmPreset.gradualBuild
    @State private var minutes = 8

    var body: some View {
        OLEDScroll {
            BentoCard {
                SectionHeaderRow("패턴", term: "BPM")
                ForEach(RhythmPreset.allCases) { p in
                    Button { preset = p } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: p.title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                                MicroCaption(p.detail)
                            }
                            Spacer()
                            if preset == p { Image(systemName: "checkmark.circle.fill").foregroundStyle(AppTheme.neonCyan) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if p != RhythmPreset.allCases.last { Hairline() }
                }
            }
            BentoCard {
                StepperRow(title: "길이", caption: "3–30분", value: $minutes, range: 3...30, unit: "분")
                MicroCaption("비트마다 화면 테두리 빛, 진동, 이어폰 저음 톤이 같이 나와요. 보관함 피드·플레이어 위에 겹쳐 쓸 수도 있어요.")
            }
        }
        .navigationTitle("페이스 메이커")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            PrimaryActionButton(title: "시작", icon: "play.fill", color: AppTheme.neonCyan) { open = true }
                .padding(.horizontal, 16).padding(.bottom, 6)
        }
        .fullScreenCover(isPresented: $open) { RhythmPacerStandaloneView(preset: preset, minutes: minutes) }
    }
}

/// 내려받기가 끝난 영상을 보관함에 기록
@MainActor
enum VaultIntake {
    static func connect(_ container: ModelContainer) {
        VaultDownloader.shared.onFinished = { name, isHLS, media in
            let ctx = container.mainContext
            let title = media.pageTitle.isEmpty ? (media.url.host ?? "영상") : media.pageTitle
            let item = VaultMediaItem(title: title, localFileName: name, isHLS: isHLS)
            item.sourceSiteName = media.url.host
            item.sourceURL = media.url.absoluteString
            ctx.insert(item)
            try? ctx.save()
            Task { await VaultFiles.finalize(item); try? ctx.save() }
        }
    }
}
