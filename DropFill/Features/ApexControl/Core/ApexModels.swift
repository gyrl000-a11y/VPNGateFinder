import Foundation
import SwiftData

/// APEX CONTROL 세션 기록 (칸에는 모두 기본값: SwiftData 가벼운 마이그레이션)
@Model
final class TrainingSessionRecord {
    #Index<TrainingSessionRecord>([\.startedAt])
    var id: UUID = UUID()
    var startedAt: Date = Date()
    var durationSec: Double = 0
    /// solo / partner
    var mode: String = "solo"
    /// 프리셋 rawValue 또는 커스텀 코스 UUID
    var courseID: String = ""
    var courseTitle: String = ""
    var hardStops: Int = 0
    var edges: Int = 0
    var ponrTaps: Int = 0
    var earlyPonr: Int = 0
    var autoBrakes: Int = 0
    var driftCorrections: Int = 0
    var avgBPM: Double = 0
    var peakBPM: Double = 0
    var finished: Bool = false
    var released: Bool = false
    var rulesRaw: [String] = []
    var note: String = ""

    init() {}
}

/// CUSTOM LAB에서 만든 코스 (단계 목록은 JSON으로)
@Model
final class CustomCourseModel {
    var id: UUID = UUID()
    var title: String = ""
    var mode: String = "solo"
    var stepsData: Data = Data()
    var rulesRaw: [String] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init() {}

    var steps: [CourseStep] {
        get { (try? JSONDecoder().decode([CourseStep].self, from: stepsData)) ?? [] }
        set { stepsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var rules: Set<HardcoreRule> {
        get { Set(rulesRaw.compactMap(HardcoreRule.init(rawValue:))) }
        set { rulesRaw = newValue.map(\.rawValue).sorted() }
    }
}
