import Foundation
import SwiftData

/// 파일 앱에서 가져온 로컬 모델 (LLM·이미지 생성)
@Model
public final class InstalledAIModel {
    public enum Kind: String, CaseIterable, Sendable {
        case llm, sd15, sdxlTurbo
        public var title: String {
            switch self {
            case .llm: return "언어 모델"
            case .sd15: return "이미지 · SD"
            case .sdxlTurbo: return "이미지 · SDXL Turbo"
            }
        }
        public var isDiffusion: Bool { self != .llm }
    }

    public var id: UUID = UUID()
    public var name: String = ""
    public var kind: String = Kind.llm.rawValue
    public var folderName: String = ""
    public var sizeBytes: Int64 = 0
    public var isActive: Bool = false
    public var createdAt: Date = Date()

    public init(name: String, kind: Kind, folderName: String, sizeBytes: Int64) {
        self.name = name
        self.kind = kind.rawValue
        self.folderName = folderName
        self.sizeBytes = sizeBytes
    }

    public var modelKind: Kind { Kind(rawValue: kind) ?? .llm }
    public var folderURL: URL { AIPaths.models(modelKind).appendingPathComponent(folderName, isDirectory: true) }
}

/// 시나리오·롤플레이 프리셋
@Model
public final class ScenarioPreset {
    public var id: UUID = UUID()
    public var title: String = ""
    public var systemPrompt: String = ""
    public var persona: String = ""
    /// 반말 / 존댓말 / 구어체 등
    public var speechStyle: String = ""
    public var fewShotExamples: String = ""
    public var forceKorean: Bool = true
    public var thinking: Bool = false
    public var temperature: Float = 0.8
    public var topP: Float = 0.9
    public var repetitionPenalty: Float = 1.12
    public var maxTokens: Int = 512
    public var updatedAt: Date = Date()

    public init(title: String) { self.title = title }

    /// 모델에 줄 시스템 지시 한 덩어리
    public var instructions: String {
        var parts: [String] = []
        if !systemPrompt.isEmpty { parts.append("[세계관·상황]\n" + systemPrompt) }
        if !persona.isEmpty { parts.append("[캐릭터]\n" + persona) }
        if !speechStyle.isEmpty { parts.append("[말투]\n" + speechStyle) }
        if !fewShotExamples.isEmpty { parts.append("[대화 예시]\n" + fewShotExamples) }
        if forceKorean { parts.append("[규칙]\n항상 자연스러운 한국어로만 답한다.") }
        return parts.joined(separator: "\n\n")
    }
}

/// 오프라인 채팅 세션
@Model
public final class LocalChatSession {
    public var id: UUID = UUID()
    public var title: String = ""
    public var presetID: UUID?
    public var isEphemeral: Bool = false
    public var updatedAt: Date = Date()

    public init(title: String, presetID: UUID?) {
        self.title = title
        self.presetID = presetID
    }
}

/// 채팅 메시지
@Model
public final class LocalChatMessage {
    #Index<LocalChatMessage>([\.sessionID, \.createdAt])
    public var id: UUID = UUID()
    public var sessionID: UUID = UUID()
    /// user / assistant
    public var role: String = "user"
    public var content: String = ""
    public var linkedImageFileName: String?
    public var createdAt: Date = Date()

    public init(sessionID: UUID, role: String, content: String) {
        self.sessionID = sessionID
        self.role = role
        self.content = content
    }
}

/// 보관함에 바로 저장한 생성 이미지
@Model
public final class GeneratedImageItem {
    #Index<GeneratedImageItem>([\.createdAt])
    public var id: UUID = UUID()
    public var fileName: String = ""
    public var prompt: String = ""
    public var negativePrompt: String = ""
    public var modelName: String = ""
    public var seed: UInt64 = 0
    public var width: Int = 512
    public var height: Int = 512
    public var createdAt: Date = Date()

    public init(fileName: String, prompt: String, negativePrompt: String, modelName: String,
                seed: UInt64, width: Int, height: Int) {
        self.fileName = fileName
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.modelName = modelName
        self.seed = seed
        self.width = width
        self.height = height
    }

    public var fileURL: URL { AIPaths.generated.appendingPathComponent(fileName) }
}

/// 호스트 앱 저장소에 등록할 모델 목록
public enum LocalAIModels {
    public static var all: [any PersistentModel.Type] {
        [InstalledAIModel.self, ScenarioPreset.self, LocalChatSession.self, LocalChatMessage.self, GeneratedImageItem.self]
    }
}

/// 앱 샌드박스 안 보관 위치 (iCloud 백업 제외, 잠금 중 읽기 불가)
public enum AIPaths {
    public static let vault: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Vault", isDirectory: true)
    public static let modelsRoot = vault.appendingPathComponent("AIModels", isDirectory: true)
    public static let generated = vault.appendingPathComponent("Generated", isDirectory: true)

    public static func models(_ kind: InstalledAIModel.Kind) -> URL {
        modelsRoot.appendingPathComponent(kind == .llm ? "LLM" : "Diffusion", isDirectory: true)
    }

    public static func prepare() {
        for d in [vault, modelsRoot, models(.llm), models(.sd15), generated] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            protect(d)
        }
    }

    public static func protect(_ url: URL) {
        var u = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: url.path)
    }

    /// 폴더 전체 크기
    public static func size(of dir: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}
