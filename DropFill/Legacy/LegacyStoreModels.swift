import Foundation
import SwiftData

// v3.0에서 없앤 기능(Google Drive 자동 백업, 로컬 AI)의 저장 모델.
// 기능은 지웠지만 개인 저장소(private.store)의 구조를 그대로 두려고 모델 정의만 남긴다.
// 구조가 바뀌면 SwiftData가 저장소를 옮기다 실패할 수 있고, 그러면 주기·기록 전체를 못 여는 위험이 있어서.
// 이름과 칸은 예전 그대로여야 한다 (SwiftData는 클래스 이름으로 표를 찾음). 남은 줄은 StorageJanitor가 지운다.

/// 예전 Google Drive 자동 백업 설정. 지금은 lastBackupDate만 '마지막 로컬 백업 시각'으로 쓴다.
@Model
final class BackupSettings {
    var googleDriveAutoBackupEnabled: Bool = false
    var lastBackupDate: Date?
    var driveFileID: String?
    var driveFolderID: String?
    var autoBackupIntervalHours: Int = 24

    init() {}
}

@Model
final class InstalledAIModel {
    var id: UUID = UUID()
    var name: String = ""
    var kind: String = "llm"
    var folderName: String = ""
    var sizeBytes: Int64 = 0
    var isActive: Bool = false
    var createdAt: Date = Date()

    init() {}
}

@Model
final class ScenarioPreset {
    var id: UUID = UUID()
    var title: String = ""
    var systemPrompt: String = ""
    var persona: String = ""
    var speechStyle: String = ""
    var fewShotExamples: String = ""
    var forceKorean: Bool = true
    var thinking: Bool = false
    var temperature: Float = 0.8
    var topP: Float = 0.9
    var repetitionPenalty: Float = 1.12
    var maxTokens: Int = 512
    var updatedAt: Date = Date()

    init() {}
}

@Model
final class LocalChatSession {
    var id: UUID = UUID()
    var title: String = ""
    var presetID: UUID?
    var isEphemeral: Bool = false
    var updatedAt: Date = Date()

    init() {}
}

@Model
final class LocalChatMessage {
    #Index<LocalChatMessage>([\.sessionID, \.createdAt])
    var id: UUID = UUID()
    var sessionID: UUID = UUID()
    var role: String = "user"
    var content: String = ""
    var linkedImageFileName: String?
    var createdAt: Date = Date()

    init() {}
}

@Model
final class GeneratedImageItem {
    #Index<GeneratedImageItem>([\.createdAt])
    var id: UUID = UUID()
    var fileName: String = ""
    var prompt: String = ""
    var negativePrompt: String = ""
    var modelName: String = ""
    var seed: UInt64 = 0
    var width: Int = 512
    var height: Int = 512
    var createdAt: Date = Date()

    init() {}
}
