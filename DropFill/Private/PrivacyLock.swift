import LocalAuthentication
import SwiftUI
import UIKit

/// 개인 탭 잠금 상태. 앱이 백그라운드로 가면 다시 잠근다.
@MainActor
@Observable
final class PrivacyLock {
    static let shared = PrivacyLock()
    private static let key = "privateLockEnabled"

    private(set) var unlocked = false
    var lockEnabled: Bool {
        didSet { UserDefaults.standard.set(lockEnabled, forKey: Self.key) }
    }
    private(set) var lastError: String?
    @ObservationIgnored private var authenticating = false

    init() {
        lockEnabled = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
    }

    var isOpen: Bool { !lockEnabled || unlocked }

    /// 생체 인증 종류에 맞는 버튼 문구 (한 번만 확인해서 기억)
    @ObservationIgnored private(set) lazy var methodName: String = {
        let c = LAContext()
        _ = c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch c.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "암호"
        }
    }()

    /// 앱이 완전히 앞에 오기 전에 부르면 Face ID가 '쓸 수 없음'(LocalAuthentication 오류 6 등)으로 바로 실패한다.
    /// 잠금 화면·앱 전환기에서 돌아올 때 생기던 오류. 그래서 앞에 올 때까지 미뤘다가 한 번 다시 시도한다.
    @ObservationIgnored private var retried = false

    func unlock() {
        guard !authenticating, !isOpen else { return }
        guard UIApplication.shared.applicationState == .active else { return }   // 화면이 앞에 오면 게이트가 다시 부름
        authenticating = true
        lastError = nil
        let c = LAContext()
        c.localizedCancelTitle = "취소"
        // 생체 인증이 안 되면 기기 암호로 대신함
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "개인 탭을 열어요") { ok, err in
            Task { @MainActor in
                self.authenticating = false
                if ok {
                    self.unlocked = true
                    self.lastError = nil
                    self.retried = false
                    return
                }
                let code = (err as? LAError)?.code
                switch code {
                case .userCancel?, .appCancel?, .systemCancel?:
                    break
                case .biometryLockout?:
                    self.lastError = "Face ID가 잠겼어요. 기기 암호로 한 번 풀면 다시 쓸 수 있어요."
                case .passcodeNotSet?:
                    self.lastError = "기기 암호를 설정해야 잠금을 쓸 수 있어요."
                case .authenticationFailed?:
                    self.lastError = "인증에 실패했어요. 다시 눌러 주세요."
                default:
                    // 화면 전환 중에 잠깐 쓸 수 없던 경우: 조용히 한 번만 다시 시도
                    if !self.retried {
                        self.retried = true
                        try? await Task.sleep(for: .milliseconds(600))
                        self.unlock()
                    }
                }
            }
        }
    }

    func lock() { unlocked = false }

    /// 개인 기록을 다루는 다른 화면(설정 → 백업)에서 쓰는 1회 확인. 잠금을 안 쓰거나 이미 열려 있으면 바로 통과.
    func authenticate(reason: String) async -> Bool {
        if isOpen || UITestMode.underTests { return true }
        let c = LAContext()
        c.localizedCancelTitle = "취소"
        let ok = (try? await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        if ok { unlocked = true }
        return ok
    }

    /// 잠금을 끌 때도 본인 확인 (잠금 해제된 폰을 남이 들고 있을 때 끄지 못하게)
    func setEnabled(_ on: Bool) {
        if on { lockEnabled = true; return }
        let c = LAContext()
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "개인 탭 잠금을 꺼요") { ok, _ in
            Task { @MainActor in if ok { self.lockEnabled = false } }
        }
    }
}

/// 잠긴 동안 내용 대신 잠금 화면을 보여 준다
struct PrivateSectionGateView<Content: View>: View {
    private let lock = PrivacyLock.shared
    @Environment(\.scenePhase) private var phase
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        if lock.isOpen {
            content()
        } else {
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "lock.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(AppTheme.neonGreen)
                    .frame(width: 72, height: 72)
                    .background(AppTheme.neonGreen.opacity(0.15), in: .circle)
                VStack(spacing: 6) {
                    Text(verbatim: "잠겨 있음").font(.system(size: 22, weight: .bold)).foregroundStyle(AppTheme.textPrimary)
                    MicroCaption("개인 기록은 이 기기 안에만 저장돼요.")
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 240)
                }
                PrimaryActionButton(title: "\(lock.methodName)로 열기", icon: "faceid") { lock.unlock() }
                    .accessibilityIdentifier("private.unlock")
                    .frame(maxWidth: 260)
                if let e = lock.lastError {
                    MicroCaption(e, color: AppTheme.neonCrimson)
                }
                Spacer()
                MicroCaption("설정 → 보안 · 개인 탭에서 잠금을 끌 수 있어요.", color: AppTheme.textTertiary)
                    .frame(maxWidth: 260)
                    .padding(.bottom, 24)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.bgBase)
            .onAppear { lock.unlock() }
            // 잠금 화면·다른 앱에서 돌아와 완전히 앞에 왔을 때 시도
            .onChange(of: phase) { _, p in
                if p == .active { Task { try? await Task.sleep(for: .milliseconds(350)); lock.unlock() } }
            }
        }
    }
}

/// 앱 전환기 스냅샷에 개인 화면이 보이지 않게 덮는 화면
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Rectangle().fill(AppTheme.bgBase)
            Image(systemName: "lock.fill")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .ignoresSafeArea()
    }
}
