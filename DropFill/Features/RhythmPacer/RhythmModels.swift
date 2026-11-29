import Foundation
import SwiftData

/// 사용자 커스텀 페이스메이커 프리셋
@Model
final class RhythmPresetConfig {
    var id: UUID = UUID()
    var name: String = ""
    var mode: String = RhythmPreset.gradualBuild.rawValue
    var minBPM: Int = 60
    var maxBPM: Int = 135
    var durationMin: Int = 8
    var enableEdgePulse: Bool = true
    var enableHaptic: Bool = true
    var enableAudio: Bool = true

    init(name: String, mode: RhythmPreset) {
        self.name = name
        self.mode = mode.rawValue
    }
}

/// 오늘의 챌린지 기록
@Model
final class ChallengeSessionLog {
    #Index<ChallengeSessionLog>([\.date])
    var id: UUID = UUID()
    var date: Date = Date()
    var category: String = ""
    var title: String = ""
    var targetMinutes: Int = 0
    var completed: Bool = false
    var rating: Int?

    init(category: String, title: String, targetMinutes: Int) {
        self.category = category
        self.title = title
        self.targetMinutes = targetMinutes
    }
}

/// 4가지 템포 커브
enum RhythmPreset: String, CaseIterable, Identifiable, Codable {
    case gradualBuild, waveInterval, randomSurprise, edgingBreak
    var id: String { rawValue }

    var title: String {
        switch self {
        case .gradualBuild: return "점진 가속"
        case .waveInterval: return "파도 변속"
        case .randomSurprise: return "랜덤 변속"
        case .edgingBreak: return "임계점 브레이크"
        }
    }

    var detail: String {
        switch self {
        case .gradualBuild: return "60 → 135 BPM으로 서서히 올라가요"
        case .waveInterval: return "빠름 115 BPM 40초 ↔ 느림 60 BPM 20초"
        case .randomSurprise: return "15~30초마다 55~135 BPM 사이로 3초에 걸쳐 바뀌어요"
        case .edgingBreak: return "60초 가속(80→125) 뒤 20초 완전 정지 + 역케겔 호흡"
        }
    }
}

/// 템포 커브 계산 (순수 함수라 테스트 가능)
struct RhythmCurve {
    struct Change: Equatable { var at: Double; var target: Double }

    var preset: RhythmPreset
    var duration: Double
    var minBPM: Double = 55
    var maxBPM: Double = 135
    /// 랜덤 변속 일정 (만들 때 한 번 정함)
    var schedule: [Change] = []

    init(preset: RhythmPreset, duration: Double, minBPM: Double = 55, maxBPM: Double = 135,
         random: () -> Double = { Double.random(in: 0..<1) }) {
        self.preset = preset
        self.duration = duration
        self.minBPM = minBPM
        self.maxBPM = maxBPM
        if preset == .randomSurprise {
            var t = 0.0
            var out: [Change] = [Change(at: 0, target: 70)]
            while t < duration {
                t += 15 + 15 * random()
                out.append(Change(at: t, target: (minBPM + (maxBPM - minBPM) * random()).rounded()))
            }
            schedule = out
        }
    }

    /// 지금 쉬는 구간인지 (임계점 브레이크의 20초 정지)
    func isBreak(at t: Double) -> Bool {
        preset == .edgingBreak && t.truncatingRemainder(dividingBy: 80) >= 60
    }

    /// t초 시점의 BPM (쉬는 구간은 0)
    func bpm(at t: Double) -> Double {
        let t = max(0, t)
        switch preset {
        case .gradualBuild:
            let p = duration > 0 ? min(1, t / duration) : 0
            return 60 + 75 * p
        case .waveInterval:
            let c = t.truncatingRemainder(dividingBy: 60)
            // 바뀌는 순간 2초 동안 부드럽게
            if c < 2 && t >= 2 { return 60 + (115 - 60) * (c / 2) }
            if c < 40 { return 115 }
            if c < 42 { return 115 - (115 - 60) * ((c - 40) / 2) }
            return 60
        case .randomSurprise:
            guard let i = schedule.lastIndex(where: { $0.at <= t }) else { return 70 }
            let from = i > 0 ? schedule[i - 1].target : schedule[i].target
            let p = min(1, (t - schedule[i].at) / 3)
            return from + (schedule[i].target - from) * p
        case .edgingBreak:
            let c = t.truncatingRemainder(dividingBy: 80)
            if c >= 60 { return 0 }
            return 80 + 45 * (c / 60)
        }
    }
}
