import Foundation
import Observation
import SwiftData

/// LLM 장면 → 이미지 2단계: ① LLM이 영어 프롬프트 작성(편집 시트) ② LLM 내림 → 이미지 생성 → 내림
@MainActor
@Observable
public final class SceneToImageCoordinator {
    public static let shared = SceneToImageCoordinator()

    public struct Draft: Identifiable {
        public let id = UUID()
        public let line: ChatLine
        public let prompt: String
    }

    public let engine = LocalDiffusionEngine()
    @ObservationIgnored private var waiter: Task<Void, Never>?

    public func generate(prompt: String, model: InstalledAIModel, line: ChatLine, chat: LocalChatModel, context: ModelContext) {
        // beginDiffusion 안에서 LLM 해제 + GPU 캐시 비움
        var s = DiffusionSettings.defaults(for: model.modelKind)
        s.prompt = prompt
        engine.generate(model: model, settings: s, context: context)
        waiter?.cancel()
        waiter = Task {
            while engine.running {
                try? await Task.sleep(for: .milliseconds(300))
                if Task.isCancelled { return }
            }
            if let item = engine.lastItem, engine.error == nil {
                chat.attachImage(item.fileName, to: line)
            } else if let e = engine.error {
                chat.error = e
            }
        }
    }
}
