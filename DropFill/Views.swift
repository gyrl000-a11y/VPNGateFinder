import SwiftUI
import UIKit

/// 화면 회전 정책 (평소 탭은 세로 고정, 보관함 플레이어 진입 시만 가로/세로 허용)
enum OrientationPolicy {
    enum Mode: Equatable {
        case lockedPortrait
        case free
        case forcedLandscape
        case forcedPortrait
    }

    nonisolated static func mask(for mode: Mode) -> UIInterfaceOrientationMask {
        switch mode {
        case .lockedPortrait, .forcedPortrait:
            return .portrait
        case .free:
            return [.portrait, .landscapeLeft, .landscapeRight]
        case .forcedLandscape:
            return [.landscapeLeft, .landscapeRight]
        }
    }

    nonisolated static func toggled(currentIsLandscape: Bool) -> Mode {
        currentIsLandscape ? .forcedPortrait : .forcedLandscape
    }
}

@MainActor
final class OrientationController {
    static let shared = OrientationController()
    private(set) var mode: OrientationPolicy.Mode = .lockedPortrait

    var allowedMask: UIInterfaceOrientationMask {
        OrientationPolicy.mask(for: mode)
    }

    func unlockForPlayer() {
        apply(.free, requestGeometry: false)
    }

    func toggleOrientation(currentIsLandscape: Bool) {
        apply(OrientationPolicy.toggled(currentIsLandscape: currentIsLandscape), requestGeometry: true)
    }

    func lockPortrait() {
        apply(.lockedPortrait, requestGeometry: true)
    }

    private func apply(_ newMode: OrientationPolicy.Mode, requestGeometry: Bool) {
        mode = newMode
        let mask = allowedMask
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for window in ws.windows {
                var vc = window.rootViewController
                while let presented = vc?.presentedViewController {
                    presented.setNeedsUpdateOfSupportedInterfaceOrientations()
                    vc = presented
                }
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if requestGeometry {
                ws.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            }
        }
    }
}

final class DropFillAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationController.shared.allowedMask }
    }
}

@main
struct DropFillApp: App {
    @UIApplicationDelegateAdaptor(DropFillAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    @State private var bgTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        UITestMode.prepareSettings()
        if !UITestMode.underTests {
            Notifier.shared.setup()
            DropAlarm.reschedule()
            // v2.6 로컬 AI가 받아 둔 모델(수십 GB)·생성 이미지·카메라 파일을 한 번 지움
            StorageJanitor.shared.runOnceAfterUpdate()
        }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
            .onChange(of: phase) { _, p in
                // 보관함·피드·스텔스 브라우저 소리가 잠금 화면·제어 센터에 뜨지 않게
                if p != .active { MediaPrivacy.leaveForeground(background: p == .background) }
                else { MediaPrivacy.enterForeground() }
                if p == .background {
                    PrivacyLock.shared.lock()
                    CookieKeeper.save()
                    // 잠깐이라도 더 살아 있도록 (iOS가 약 30초 허용)
                    bgTask = UIApplication.shared.beginBackgroundTask {
                        UIApplication.shared.endBackgroundTask(bgTask)
                        bgTask = .invalid
                    }
                } else if p == .active {
                    if bgTask != .invalid {
                        UIApplication.shared.endBackgroundTask(bgTask)
                        bgTask = .invalid
                    }
                    HapticCoachEngine.shared.handleForegroundRecovery()
                    ClipModel.shared.captureOnActivate()
                }
            }
    }
}

extension Site {
    /// 탭별 포인트 색: Supreme 레드, Palace 시안
    var accent: Color { self == .supreme ? AppTheme.neonCrimson : AppTheme.neonCyan }
}

struct ContentView: View {
    // @StateObject: 웹뷰가 든 모델을 화면이 다시 만들어져도 한 번만 생성 (@State는 매번 새로 만듦)
    // 단위 테스트 호스트로 뜰 때도 실제 사이트를 열지 않음 (영상·WebGL이 테스트 WebKit을 막음)
    @StateObject private var supreme = BrowserModel(site: .supreme, autoload: !UITestMode.underTests)
    @StateObject private var palace = BrowserModel(site: .palace, autoload: !UITestMode.underTests)
    // 실행 인자 "-startTab palace" 로 시작 탭 지정 가능 (테스트용)
    @State private var tab = UserDefaults.standard.string(forKey: "startTab") ?? Site.supreme.rawValue
    @Environment(\.scenePhase) private var phase

    private var tint: Color {
        switch tab {
        case Site.supreme.rawValue: return Site.supreme.accent
        case Site.palace.rawValue: return Site.palace.accent
        default: return AppTheme.neonGreen
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Supreme", systemImage: "s.square.fill", value: Site.supreme.rawValue) {
                BrowserScreen(model: supreme)
            }
            .badge(supreme.gate == .none ? nil : Text(verbatim: "!"))
            Tab("Palace", systemImage: "triangle.fill", value: Site.palace.rawValue) {
                BrowserScreen(model: palace)
            }
            .badge(palace.gate == .none ? nil : Text(verbatim: "!"))
            Tab("개인", systemImage: "lock.fill", value: "private") {
                PrivateSectionGateView { PrivateHubView() }
            }
            Tab("설정", systemImage: "gearshape.fill", value: "settings") {
                SettingsView()
            }
        }
        .tint(tint)
        // Supreme·Palace 탭에서는 탭 막대를 항상 그대로 (사용자 요청), 개인·설정 탭은 스크롤하면 작아짐.
        // UI 테스트에선 탭 버튼이 항상 보이게
        .tabBarMinimizeBehavior(UITestMode.on || tab == Site.supreme.rawValue || tab == Site.palace.rawValue
                                ? .never : .onScrollDown)
        .preferredColorScheme(.dark)
        .overlay {
            // 앱 전환기 스냅샷에 개인 탭 내용이 보이지 않게
            if tab == "private" && phase != .active { PrivacyCover() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dropFillFocus)) { n in
            if let site = n.object as? String { tab = site }
        }
        .onAppear {
            if UITestMode.on {
                UITestMode.loadFixture(into: supreme)
                UITestMode.loadFixture(into: palace)
            }
        }
    }
}

/// 웹이 시계·배터리 줄 밑으로 올라왔을 때 글자가 보이도록 위쪽만 살짝 어둡게
struct StatusBarShade: View {
    /// 창의 시계·배터리 줄 높이 (겹친 화면에서 안전 영역이 0으로 잡혀도 줄 전체를 덮게)
    private var windowTop: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.top ?? 0
    }

    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: max(g.safeAreaInsets.top, windowTop) + 10)
                .ignoresSafeArea(edges: .top)
        }
        .allowsHitTesting(false)
    }
}

struct WebContainer: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// 웹 위에 떠 있는 유리 띠 높이만큼 '안전 영역'을 늘려 줌.
/// WebKit은 scrollView.contentInset이 아니라 안전 영역으로 '가려진 곳'을 계산하므로,
/// 이렇게 해야 페이지 맨 위에 고정된 장바구니·메뉴 막대도 띠 아래에서 시작한다.
struct InsetWebContainer: UIViewControllerRepresentable {
    let view: UIView
    var topInset: CGFloat
    var scrollView: UIScrollView?

    func makeUIViewController(context: Context) -> Host { Host(content: view) }

    func updateUIViewController(_ vc: Host, context: Context) {
        vc.setTop(topInset, scrollView: scrollView)
    }

    final class Host: UIViewController {
        let content: UIView
        init(content: UIView) { self.content = content; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            content.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: view.topAnchor),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }

        /// 맨 위에 있었으면 늘어난 여백 아래에서도 맨 위로 맞춤
        func setTop(_ h: CGFloat, scrollView sv: UIScrollView?) {
            guard abs(additionalSafeAreaInsets.top - h) > 0.5 else { return }
            let atTop = sv.map { $0.contentOffset.y <= -$0.adjustedContentInset.top + 2 } ?? false
            additionalSafeAreaInsets.top = h
            view.layoutIfNeeded()
            if atTop, let sv {
                sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: -sv.adjustedContentInset.top), animated: false)
            }
        }
    }
}

/// Supreme·Palace 드랍 런처: 위 상태 띠 · 가운데 웹 최대 · 아래 엄지 영역 빠른 행동 막대
struct BrowserScreen: View {
    let model: BrowserModel
    private let settings = SettingsStore.shared
    @State private var showDiag = false

    private var accent: Color { model.site.accent }

    /// 아래로 스크롤하면 위 상태 띠·아래 막대를 접어 웹을 화면 끝까지 씀 (탭 막대가 작아질 때 같이)
    private var hidden: Bool { model.chromeHidden && model.gate == .none }

    @State private var topBarHeight: CGFloat = 0

    var body: some View {
        // 웹을 시계·배터리 줄 밑까지 깔고, 처음엔 그 아래에서 시작 → 위로 넘기면 그 공간까지 씀 (사파리처럼)
        InsetWebContainer(view: model.container, topInset: topBarHeight, scrollView: model.webView.scrollView)
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .top) { StatusBarShade() }
            // 위 상태 띠는 웹 위에 떠 있는 유리. 띠 높이만큼 안전 영역을 늘려 페이지 고정 머리말도 띠 아래에서 시작
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    if !hidden { statusStrip.transition(.move(edge: .top).combined(with: .opacity)) }
                    // 드랍 카운트다운 (알림을 켠 사이트, 24시간 전부터). 30초마다 보일지 다시 판단
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        if DropCountdownBar.visible(site: model.site, now: ctx.date),
                           !hidden || DropCountdownBar.urgent(site: model.site, now: ctx.date) {
                            DropCountdownBar(site: model.site)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    if let banner = model.gate.banner { gateBanner(banner) }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { h in topBarHeight = h }
            }
            .overlay(alignment: .top) {
                if model.isLoading {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(accent)
                        .padding(.top, topBarHeight)
                }
            }
            // 알림 문구는 웹 영역 안쪽에 띄움 (위 상태 띠와 겹치던 문제)
            .overlay(alignment: .top) {
                if let t = model.toast {
                    Text(verbatim: t)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .glassEffect(.regular.tint(accent.opacity(0.25)), in: .capsule)
                        .padding(.top, topBarHeight + 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if hidden { miniBar.transition(.scale.combined(with: .opacity)) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !hidden { toolbar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(.snappy(duration: 0.25), value: hidden)
            .background(AppTheme.bgBase)
            .animation(.snappy, value: model.toast)
            .animation(.snappy, value: model.gate)
            .sheet(isPresented: $showDiag) {
                DiagSheet(model: model)
            }
    }

    /// 위쪽 얇은 상태 띠: 사이트 · 자동입력 상태 · 빠른 새로고침
    private var statusStrip: some View {
        HStack(spacing: 8) {
            Circle().fill(accent).frame(width: 8, height: 8)
            Text(verbatim: model.site == .supreme ? "Supreme" : "Palace")
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(AppTheme.textPrimary)
            StatusPill(text: settings.autofillOn ? "자동입력 켬" : "자동입력 끔",
                       color: settings.autofillOn ? AppTheme.neonGreen : AppTheme.textTertiary)
            if settings.autoCheckoutOn {
                StatusPill(text: "자동 진행", color: AppTheme.neonAmber, icon: "bolt.fill")
            }
            Spacer(minLength: 4)
            Button { model.guarded("새로고침") { model.reload() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 32)
                    .background(accent.opacity(0.15), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("새로고침")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private func gateBanner(_ banner: String) -> some View {
        let c = model.gate == .captcha ? AppTheme.neonCrimson : AppTheme.neonAmber
        return VStack(spacing: 2) {
            Text(verbatim: banner).font(.footnote.weight(.bold))
            if !model.gateInfo.isEmpty {
                Text(verbatim: model.gateInfo).font(.caption.monospacedDigit())
            }
        }
        .foregroundStyle(c)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(c.opacity(0.15))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// 화면 아래 엄지 영역에 떠 있는 빠른 행동 막대
    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                bar("chevron.left", "뒤로", enabled: model.canGoBack) { model.guarded("뒤로 가기") { model.goBack() } }
                bar("chevron.right", "앞으로", enabled: model.canGoForward) { model.guarded("앞으로 가기") { model.goForward() } }
                bar("house", "홈") { model.guarded("홈으로 이동") { model.goHome() } }
                bar("cart", "장바구니") { model.guarded("장바구니로 이동") { model.openCart() } }
                bar("wand.and.stars", "다시 채우기", color: accent) { model.refill() }
                if settings.diagMode {
                    bar("ladybug", "진단") { showDiag = true }
                        .accessibilityIdentifier("diagButton")
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 50)
            .glassEffect(.regular.interactive(), in: .capsule)

            autoButton(size: 50)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .padding(.top, 6)
    }

    /// 자동 진행: 켜져 있으면 포인트 색으로 채워 상태가 한눈에 보이게
    private func autoButton(size: CGFloat) -> some View {
        Button {
            settings.autoCheckoutOn.toggle()
            model.showToast(settings.autoCheckoutOn ? "자동 진행 켬" : "자동 진행 끔")
        } label: {
            Image(systemName: settings.autoCheckoutOn ? "bolt.fill" : "bolt.slash")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(settings.autoCheckoutOn ? Color.black : AppTheme.textSecondary)
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .glassEffect(settings.autoCheckoutOn ? .regular.tint(accent).interactive() : .regular.interactive(), in: .circle)
        .accessibilityLabel(settings.autoCheckoutOn ? "자동 진행 끄기" : "자동 진행 켜기")
    }

    /// 막대를 접었을 때 오른쪽 아래에 남는 작은 유리 버튼 (누르면 막대를 다시 펼침)
    private var miniBar: some View {
        HStack(spacing: 8) {
            Button { model.chromeHidden = false } label: {
                Image(systemName: "chevron.up").font(.system(size: 15, weight: .bold))
                    .foregroundStyle(AppTheme.textPrimary).frame(width: 42, height: 42)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("도구 막대 펼치기")
            autoButton(size: 42)
        }
        .padding(.trailing, 14)
        .padding(.bottom, 8)
    }

    private func bar(_ icon: String, _ label: String, enabled: Bool = true, color: Color = AppTheme.textPrimary,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? color : AppTheme.textTertiary.opacity(0.6))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct DiagSheet: View {
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: model.diag.isEmpty
                     ? "아직 기록이 없어요. 문제가 있는 화면(장바구니·체크아웃)을 연 채로 몇 초 기다린 뒤 다시 열어 보세요."
                     : model.diagText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppTheme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("diagText")
            }
            .background(AppTheme.bgBase)
            .navigationTitle("진단 결과 · \(model.site.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("지우기") { model.clearDiag() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(copied ? "복사됨" : "복사") {
                        UIPasteboard.general.string = model.diagText
                        copied = true
                    }
                }
                ToolbarItem(placement: .bottomBar) { Button("닫기") { dismiss() } }
            }
        }
    }
}
