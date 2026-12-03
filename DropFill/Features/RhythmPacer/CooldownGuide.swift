import SwiftUI

/// 챌린지·엣징 쿨다운 단계별 한글 행동 지시 (순수 함수, 테스트 가능)
enum CooldownGuide {
    enum Phase: Equatable {
        case inhale
        case exhale
        case preparingResume
    }

    nonisolated static func phase(remainingSeconds: Int, totalSeconds: Int, breathIn: Bool) -> Phase {
        if remainingSeconds <= 3 && totalSeconds >= 6 {
            return .preparingResume
        }
        return breathIn ? .inhale : .exhale
    }

    nonisolated static func instruction(remainingSeconds: Int, totalSeconds: Int, breathIn: Bool) -> String {
        switch phase(remainingSeconds: remainingSeconds, totalSeconds: totalSeconds, breathIn: breathIn) {
        case .inhale:
            return "손 떼고 정지 · 4초 코로 들숨 (아랫배·항문 힘 툭 풀기)"
        case .exhale:
            return "4초 입으로 길게 날숨 · 역케겔 유지"
        case .preparingResume:
            return "잠시 뒤 다시 시작 · 골반 힘 푼 상태 유지"
        }
    }

    nonisolated static func shortLabel(for phase: Phase) -> String {
        switch phase {
        case .inhale: return "들숨"
        case .exhale: return "날숨"
        case .preparingResume: return "재개 준비"
        }
    }
}

/// 화면 중앙을 가리지 않는 슬림한 상단/하단 반투명 유리 쿨다운 안내 캡슐
struct CooldownGuideCapsule: View {
    let remaining: Int
    let total: Int
    let breathIn: Bool
    var onResume: (() -> Void)? = nil

    private var phase: CooldownGuide.Phase {
        CooldownGuide.phase(remainingSeconds: remaining, totalSeconds: total, breathIn: breathIn)
    }

    private var tint: Color {
        switch phase {
        case .inhale: return AppTheme.neonCyan
        case .exhale: return AppTheme.neonViolet
        case .preparingResume: return AppTheme.neonGreen
        }
    }

    private var icon: String {
        switch phase {
        case .inhale: return "wind"
        case .exhale: return "lungs.fill"
        case .preparingResume: return "play.circle.fill"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tint)
            Text(verbatim: CooldownGuide.instruction(remainingSeconds: remaining, totalSeconds: total, breathIn: breathIn))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Text(verbatim: "\(max(0, remaining))초")
                .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
            if let onResume {
                Button("재개", action: onResume)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(tint, in: .capsule)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glassEffect(.regular.tint(tint.opacity(0.28)), in: .capsule)
        .accessibilityElement(children: .combine)
    }
}
