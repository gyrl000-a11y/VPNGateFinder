import Foundation
import SwiftData

/// 생리 시작/종료 기록
@Model
final class CycleRecord {
    #Index<CycleRecord>([\.startDate])
    var id: UUID = UUID()
    var startDate: Date = Date()
    var endDate: Date?
    var note: String?

    init(startDate: Date, endDate: Date? = nil, note: String? = nil) {
        self.startDate = startDate
        self.endDate = endDate
        self.note = note
    }

    var period: CycleCalculator.Period { .init(start: startDate, end: endDate) }
}

/// 하루 기록 (관계·PMS·메모). 기초체온·배란테스트는 나중 확장용 칸만 둠
@Model
final class CycleDailyLog {
    #Index<CycleDailyLog>([\.date])
    var date: Date = Date()
    var hadIntimacy: Bool = false
    /// 0 없음, 1 약함, 2 중간, 3 심함
    var pmsSeverity: Int = 0
    var memo: String?
    var basalTemperature: Double?
    var lhPositive: Bool?

    init(date: Date) { self.date = Calendar.current.startOfDay(for: date) }
}

/// 주기 레이더 설정 (한 개만 씀)
@Model
final class CycleSettings {
    var defaultCycleLength: Int = 28
    var defaultPeriodLength: Int = 5
    var notificationsEnabled: Bool = true
    var pmsAlertDaysBefore: Int = 2
    var excludeOutliers: Bool = true

    init() {}
}

/// 개인 탭 데이터 저장소: 앱 샌드박스 안, iCloud 백업 제외, 잠금 중 읽기 불가
enum PrivateStore {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Private", isDirectory: true)
    }()

    /// 개인 탭의 모든 모델 (새 모듈 모델은 여기에 추가. 칸에는 기본값을 줘야 예전 데이터가 남음)
    static let models: [any PersistentModel.Type] = [
        CycleRecord.self, CycleDailyLog.self, CycleSettings.self,
        BookmarkSite.self, VaultMediaItem.self, MediaClip.self, MediaWatchHeatmap.self,
        PFMTSessionLog.self, EdgingSessionLog.self, TrainerSettings.self,
        LibidoLog.self, EnergySaveConfig.self,
        BackupSettings.self, RhythmPresetConfig.self, ChallengeSessionLog.self,
        InstalledAIModel.self, ScenarioPreset.self, LocalChatSession.self, LocalChatMessage.self, GeneratedImageItem.self,
        TrainingSessionRecord.self, CustomCourseModel.self,
    ]

    static let container: ModelContainer? = {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
            var dir = directory
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? dir.setResourceValues(rv)
            let config = ModelConfiguration(url: directory.appendingPathComponent("private.store"))
            return try ModelContainer(for: Schema(PrivateStore.models), configurations: config)
        } catch {
            return nil
        }
    }()
}
