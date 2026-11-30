import SwiftUI

// APEX CONTROL v2.1 — 침실 암실·파트너 실전용 시각 전용 코치.
// 이 폴더(Features/ApexControl) 안에서는 소리·진동을 절대 쓰지 않는다 (CI가 검사).

enum ApexMode: String, Codable, CaseIterable, Identifiable {
    case solo, partner
    var id: String { rawValue }
    var title: String { self == .solo ? "솔로" : "파트너" }
    var caption: String {
        self == .solo ? "혼자 하는 지속력 훈련 · 화면 도형과 PONR 패드"
            : "파트너와 실전 · 화면을 거의 끈 채 허공 제스처로 조작"
    }
}

/// 12가지 동작 단계
enum ApexPhase: String, Codable, CaseIterable, Identifiable {
    case shallowing = "SHALLOWING"
    case catRocking = "CAT_ROCKING"
    case pairing = "PAIRING"
    case pistonDrive = "PISTON_DRIVE"
    case edgeSprint = "EDGE_SPRINT"
    case herClimaxLock = "HER_CLIMAX_LOCK"
    case hardStop = "HARD_STOP"
    case rescueStaticGrind = "RESCUE_STATIC_GRIND"
    case reverseKegel = "REVERSE_KEGEL"
    case angleShift = "ANGLE_SHIFT"
    case aftershockGlide = "AFTERSHOCK_GLIDE"
    case releaseUnlocked = "RELEASE_UNLOCKED"

    var id: String { rawValue }

    enum Geometry { case stroke, rock, pair, lock, still, grind, breath, angle, glide, burst }

    var title: String {
        switch self {
        case .shallowing: return "얕게 넣기"
        case .catRocking: return "치골 락킹 (밀착 문지르기)"
        case .pairing: return "호흡 맞추기"
        case .pistonDrive: return "일정 피스톤"
        case .edgeSprint: return "엣지 스프린트"
        case .herClimaxLock: return "절정 고정"
        case .hardStop: return "완전 정지"
        case .rescueStaticGrind: return "밀착 방어"
        case .reverseKegel: return "역케겔 이완"
        case .angleShift: return "각도 바꾸기"
        case .aftershockGlide: return "여운 글라이드"
        case .releaseUnlocked: return "마무리 허용"
        }
    }

    /// 쉬운 동작 소자막
    var caption: String {
        switch self {
        case .shallowing: return "입구 쪽만 얕고 천천히 움직여요. 감각을 깨우는 준비 단계예요."
        case .catRocking: return "몸을 살짝 올려 치골을 음핵에 밀착한 채, 빼지 말고 위아래로 부드럽게 문질러요."
        case .pairing: return "서로 숨 박자를 맞춰요. 들숨에 들어가고 날숨에 나와요."
        case .pistonDrive: return "도형 박자에 맞춰 같은 깊이·같은 속도로 꾸준히 움직여요."
        case .edgeSprint: return "짧게 속도를 올려 흥분을 7–8까지 끌어올려요. 넘칠 것 같으면 바로 멈춰요."
        case .herClimaxLock: return "파트너가 절정에 가까워요. 지금 속도와 리듬을 절대 바꾸지 말고 그대로 유지해요."
        case .hardStop: return "모든 움직임을 멈추고 링을 따라 숨을 길게 내쉬며 아랫배 힘을 풀어요."
        case .rescueStaticGrind: return "빼지 말고 깊이 밀착한 채 멈추거나 아주 작게만 문질러요. 20초 버티면 사정감이 내려가요."
        case .reverseKegel: return "소변을 시원하게 볼 때처럼 골반 힘을 툭 풀어요. 조이지 마세요."
        case .angleShift: return "골반 각도나 자세를 바꿔 같은 자극이 계속되지 않게 해요."
        case .aftershockGlide: return "절정 직후 예민한 시간이에요. 45–60초 아주 느리고 부드럽게만 움직여요."
        case .releaseUnlocked: return "이제 참지 않아도 돼요. 원하는 속도로 마무리해요."
        }
    }

    /// 아주 짧은 표시 (파트너 저휘도 소자막)
    var shortCaption: String {
        switch self {
        case .shallowing: return "얕게 · 천천히"
        case .catRocking: return "밀착한 채 위아래로 문지르기"
        case .pairing: return "숨 박자 맞추기"
        case .pistonDrive: return "같은 깊이 · 같은 속도"
        case .edgeSprint: return "짧게 올리기 · 넘치면 멈춤"
        case .herClimaxLock: return "속도 고정 · 바꾸지 않기"
        case .hardStop: return "정지 · 길게 내쉬기"
        case .rescueStaticGrind: return "깊이 밀착 · 멈춤"
        case .reverseKegel: return "골반 힘 풀기"
        case .angleShift: return "각도 바꾸기"
        case .aftershockGlide: return "아주 느리게 · 부드럽게"
        case .releaseUnlocked: return "마무리"
        }
    }

    /// OLED 화면 색
    var color: Color {
        switch self {
        case .shallowing: return Color(hex: 0x38BDF8)
        case .catRocking: return AppTheme.neonAmber
        case .pairing: return AppTheme.neonViolet
        case .pistonDrive: return Color(hex: 0xFB923C)
        case .edgeSprint: return AppTheme.neonCrimson
        case .herClimaxLock: return AppTheme.neonPink
        case .hardStop: return Color(hex: 0xF8FAFC)
        case .rescueStaticGrind: return Color(hex: 0x60A5FA)
        case .reverseKegel: return AppTheme.neonCyan
        case .angleShift: return Color(hex: 0xA3E635)
        case .aftershockGlide: return Color(hex: 0xC084FC)
        case .releaseUnlocked: return AppTheme.neonGreen
        }
    }

    var geometry: Geometry {
        switch self {
        case .shallowing, .pistonDrive, .edgeSprint: return .stroke
        case .catRocking: return .rock
        case .pairing: return .pair
        case .herClimaxLock: return .lock
        case .hardStop: return .still
        case .rescueStaticGrind: return .grind
        case .reverseKegel: return .breath
        case .angleShift: return .angle
        case .aftershockGlide: return .glide
        case .releaseUnlocked: return .burst
        }
    }

    /// 기본 템포 (멈춤·호흡 단계는 0)
    var defaultBPM: Int {
        switch self {
        case .shallowing: return 50
        case .catRocking: return 72
        case .pairing: return 60
        case .pistonDrive: return 84
        case .edgeSprint: return 120
        case .herClimaxLock: return 90
        case .hardStop, .reverseKegel: return 0
        case .rescueStaticGrind: return 40
        case .angleShift: return 66
        case .aftershockGlide: return 36
        case .releaseUnlocked: return 100
        }
    }

    /// 호흡 링(2단 들숨 → 7초 날숨)을 띄울 단계
    var usesBreathRing: Bool { self == .hardStop || self == .rescueStaticGrind || self == .reverseKegel || self == .pairing }

    /// 도형 움직임 크기 (0~1)
    var amplitude: Double {
        switch self {
        case .shallowing: return 0.35
        case .rescueStaticGrind: return 0.12
        case .aftershockGlide: return 0.45
        case .hardStop, .reverseKegel: return 0
        default: return 1
        }
    }

    /// 멈춤·방어 계열 (규칙 계산에 씀)
    var isStop: Bool { self == .hardStop || self == .rescueStaticGrind }
}

/// 코스의 한 단계
struct CourseStep: Codable, Hashable, Identifiable {
    var id = UUID()
    var phase: ApexPhase
    var seconds: Int
    var bpm: Int
    /// 멈춤 뒤 한숨 필수 규칙으로 붙은 단계 (다시 한숨을 붙이지 않게)
    var sigh: Bool?

    init(_ phase: ApexPhase, _ seconds: Int, bpm: Int? = nil, sigh: Bool? = nil) {
        self.phase = phase
        self.seconds = seconds
        self.bpm = bpm ?? phase.defaultBPM
        self.sigh = sigh
    }
}

/// 7대 하드코어 룰
enum HardcoreRule: String, Codable, CaseIterable, Identifiable {
    case lockoutNEdges = "LOCKOUT_N_EDGES"
    case sheFirstLockout = "SHE_FIRST_LOCKOUT"
    case zeroDriftLock = "ZERO_DRIFT_LOCK"
    case earlyPonrPenalty = "EARLY_PONR_PENALTY"
    case blindClock = "BLIND_CLOCK"
    case falseRelease = "FALSE_RELEASE"
    case mandatorySigh = "MANDATORY_SIGH"

    var id: String { rawValue }
    static let edgesToUnlock = 5

    var title: String {
        switch self {
        case .lockoutNEdges: return "5번 버티기 전 마무리 잠금"
        case .sheFirstLockout: return "파트너 먼저"
        case .zeroDriftLock: return "절정 속도 흔들림 교정"
        case .earlyPonrPenalty: return "이른 PONR 벌칙"
        case .blindClock: return "시계 숨기기"
        case .falseRelease: return "가짜 해제"
        case .mandatorySigh: return "멈출 때 한숨 필수"
        }
    }

    var caption: String {
        switch self {
        case .lockoutNEdges: return "엣지(멈춤)를 5번 채우기 전에는 '마무리 허용' 단계가 열리지 않아요. 5번 버티고 6번째에 마무리해요."
        case .sheFirstLockout: return "파트너 절정 고정을 한 번 끝내기 전에는 마무리 단계가 열리지 않아요."
        case .zeroDriftLock: return "절정 고정 중 실제 속도가 8% 넘게 바뀌면 화면 테두리로 알려요. 빠르면 위쪽 빨강, 느리면 아래쪽 금색. 폰을 매트리스에 둬야 해요."
        case .earlyPonrPenalty: return "코스 70% 전에 PONR 패드를 누르면 2분짜리 정지·역케겔 블록이 추가돼요."
        case .blindClock: return "남은 시간과 경과 시간을 숨겨요. 시간 대신 몸 감각에 집중해요."
        case .falseRelease: return "마무리가 열린 뒤 절반 확률로 20초 만에 다시 잠기고 엣지 한 번이 더 붙어요."
        case .mandatorySigh: return "멈춤·밀착 방어가 끝날 때마다 생리학적 한숨(2단 들숨 → 7초 날숨)을 한 번 더 해야 넘어가요."
        }
    }

    var modes: [ApexMode] {
        switch self {
        case .sheFirstLockout, .zeroDriftLock: return [.partner]
        case .earlyPonrPenalty: return [.solo]
        default: return [.solo, .partner]
        }
    }
}

/// 코스 (프리셋 또는 CUSTOM LAB)
struct ApexCourse: Identifiable, Hashable {
    var id: String
    var title: String
    var subtitle: String
    var caption: String
    var mode: ApexMode
    var steps: [CourseStep]
    var rules: Set<HardcoreRule> = []

    var totalSeconds: Int { steps.reduce(0) { $0 + $1.seconds } }
}

/// 프리셋: 솔로 4 + 파트너 4
enum ProtocolPresets {
    static func cycle(_ n: Int, _ steps: [CourseStep]) -> [CourseStep] {
        (0..<n).flatMap { _ in steps.map { var s = $0; s.id = UUID(); return s } }
    }

    static let solo: [ApexCourse] = [
        ApexCourse(id: "IRON_VAULT", title: "IRON VAULT", subtitle: "철벽 금고",
                   caption: "엣지 → 정지 → 역케겔을 5번 반복해 사정 직전에서 버티는 힘을 길러요. 약 22분.",
                   mode: .solo,
                   steps: [CourseStep(.shallowing, 90)]
                       + cycle(5, [CourseStep(.pistonDrive, 120, bpm: 78), CourseStep(.edgeSprint, 40),
                                   CourseStep(.hardStop, 40), CourseStep(.reverseKegel, 30)])
                       + [CourseStep(.releaseUnlocked, 90)],
                   rules: [.lockoutNEdges]),
        ApexCourse(id: "SYMPATHETIC_HIJACK", title: "SYMPATHETIC HIJACK", subtitle: "흥분 신경 끊기",
                   caption: "흥분이 오를 때마다 한숨 호흡으로 긴장(교감신경)을 끊어 내는 연습이에요. 약 18분.",
                   mode: .solo,
                   steps: [CourseStep(.shallowing, 60)]
                       + cycle(4, [CourseStep(.pistonDrive, 150, bpm: 80), CourseStep(.hardStop, 30),
                                   CourseStep(.pairing, 40, bpm: 50)])
                       + [CourseStep(.releaseUnlocked, 90)],
                   rules: [.mandatorySigh]),
        ApexCourse(id: "PLATEAU_TORTURE", title: "PLATEAU TORTURE", subtitle: "고원 버티기",
                   caption: "흥분 6–7 근처를 오래 유지하는 고원 훈련. 속도를 조금씩 바꾸며 넘치지 않게 버텨요. 약 20분.",
                   mode: .solo,
                   steps: [CourseStep(.shallowing, 60), CourseStep(.pistonDrive, 180, bpm: 72)]
                       + cycle(3, [CourseStep(.pistonDrive, 120, bpm: 92), CourseStep(.angleShift, 40),
                                   CourseStep(.pistonDrive, 120, bpm: 84), CourseStep(.reverseKegel, 30)])
                       + [CourseStep(.releaseUnlocked, 90)],
                   rules: [.blindClock]),
        ApexCourse(id: "REDLINE_SURFER", title: "REDLINE SURFER", subtitle: "레드라인 서핑",
                   caption: "빠른 스프린트로 PONR 바로 앞까지 갔다가 멈추기를 6번. 가장 어려운 코스예요. 약 16분.",
                   mode: .solo,
                   steps: [CourseStep(.pistonDrive, 90, bpm: 80)]
                       + cycle(6, [CourseStep(.edgeSprint, 45, bpm: 128), CourseStep(.hardStop, 35),
                                   CourseStep(.reverseKegel, 20), CourseStep(.pistonDrive, 60, bpm: 88)])
                       + [CourseStep(.releaseUnlocked, 90)],
                   rules: [.lockoutNEdges, .earlyPonrPenalty]),
    ]

    static let partner: [ApexCourse] = [
        ApexCourse(id: "FAST_TRACK_IGNITION", title: "FAST-TRACK IGNITION", subtitle: "빠른 점화",
                   caption: "치골 락킹으로 음핵 자극을 이어 가다 절정 고정으로 빠르게 연결해요. 약 14분.",
                   mode: .partner,
                   steps: [CourseStep(.shallowing, 90), CourseStep(.catRocking, 240), CourseStep(.pairing, 60),
                           CourseStep(.catRocking, 180, bpm: 80), CourseStep(.herClimaxLock, 120),
                           CourseStep(.aftershockGlide, 50), CourseStep(.releaseUnlocked, 90)],
                   rules: [.sheFirstLockout]),
        ApexCourse(id: "MEGA_CLIMAX", title: "MEGA-CLIMAX VASOCONGESTION", subtitle: "충분히 달아오르기",
                   caption: "천천히 오래 달아오르게(혈류가 충분히 몰리게) 한 뒤 절정으로. 서두르지 않는 코스예요. 약 25분.",
                   mode: .partner,
                   steps: [CourseStep(.shallowing, 180), CourseStep(.catRocking, 240, bpm: 64), CourseStep(.angleShift, 60),
                           CourseStep(.catRocking, 240, bpm: 72), CourseStep(.pairing, 90), CourseStep(.pistonDrive, 180, bpm: 76),
                           CourseStep(.catRocking, 180, bpm: 80), CourseStep(.herClimaxLock, 150),
                           CourseStep(.aftershockGlide, 60), CourseStep(.releaseUnlocked, 120)],
                   rules: [.sheFirstLockout, .zeroDriftLock]),
        ApexCourse(id: "MULTI_WAVE", title: "MULTI-WAVE CASCADE", subtitle: "여러 번의 파도",
                   caption: "절정 → 여운 글라이드 → 다시 락킹을 이어 여러 번의 절정을 노려요. 약 22분.",
                   mode: .partner,
                   steps: [CourseStep(.shallowing, 90), CourseStep(.catRocking, 240)]
                       + cycle(3, [CourseStep(.herClimaxLock, 90), CourseStep(.aftershockGlide, 55),
                                   CourseStep(.catRocking, 150, bpm: 70)])
                       + [CourseStep(.releaseUnlocked, 90)],
                   rules: [.zeroDriftLock]),
        ApexCourse(id: "SYNC_MARATHON", title: "SYNCHRONIZED MARATHON", subtitle: "함께 오래",
                   caption: "호흡을 맞추고 밀착 방어로 버티며 같이 오래 가는 코스. 마지막에 함께 마무리해요. 약 30분.",
                   mode: .partner,
                   steps: [CourseStep(.pairing, 120), CourseStep(.shallowing, 120)]
                       + cycle(3, [CourseStep(.pistonDrive, 240, bpm: 76), CourseStep(.rescueStaticGrind, 30),
                                   CourseStep(.catRocking, 180), CourseStep(.angleShift, 60)])
                       + [CourseStep(.herClimaxLock, 120), CourseStep(.releaseUnlocked, 120)],
                   rules: [.mandatorySigh]),
    ]

    static func courses(for mode: ApexMode) -> [ApexCourse] { mode == .solo ? solo : partner }
    static func find(_ id: String) -> ApexCourse? { (solo + partner).first { $0.id == id } }
}
