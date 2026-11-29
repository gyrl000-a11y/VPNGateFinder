import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import Observation
import os
import Tokenizers
import UIKit

/// swift-transformers 토크나이저를 MLXLMCommon.Tokenizer로 (매크로 없이 직접 연결)
struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(try await Tokenizers.AutoTokenizer.from(modelFolder: directory))
    }
}

struct TokenizerBridge: MLXLMCommon.Tokenizer {
    private let upstream: any Tokenizers.Tokenizer
    init(_ upstream: any Tokenizers.Tokenizer) { self.upstream = upstream }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

/// LLM · 이미지 생성 · 필름 카메라 GPU 힙이 절대 동시에 메모리에 올라가지 않게 하는 단일 관리자.
/// 무료 사이드로드의 실제 한도(약 4~5GB) 안에서 강제 종료를 막는다.
@MainActor
@Observable
public final class OnDeviceModelSession {
    public static let shared = OnDeviceModelSession()

    public enum ActiveEngine: Equatable, Sendable {
        case none
        case llm(UUID)
        case diffusion(UUID)
        case filmCamera
    }

    public private(set) var active: ActiveEngine = .none
    public private(set) var loading = false
    public var showMemoryBadge = UserDefaults.standard.bool(forKey: "ai.memoryBadge") {
        didSet { UserDefaults.standard.set(showMemoryBadge, forKey: "ai.memoryBadge") }
    }

    @ObservationIgnored private(set) var llmContainer: MLXLMCommon.ModelContainer?
    @ObservationIgnored private var warningObserver: NSObjectProtocol?
    /// MLX를 한 번이라도 썼을 때만 캐시를 비움 (안 쓴 상태에서 Metal 장치를 깨우지 않게)
    @ObservationIgnored private var usedMLX = false

    init() {
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { OnDeviceModelSession.shared.unloadAll() }
        }
    }

    /// 모든 엔진 해제 + MLX GPU 캐시 반환 (화면 나감·백그라운드·메모리 경고·카메라 진입)
    public func unloadAll() {
        llmContainer = nil
        if active != .filmCamera { active = .none }
        if usedMLX { MLX.Memory.clearCache() }
    }

    /// 필름 카메라가 GPU 힙을 쓰기 전에 호출
    public func enterFilmCamera() {
        unloadAll()
        active = .filmCamera
    }

    public func leaveFilmCamera() {
        if active == .filmCamera { active = .none }
    }

    /// 언어 모델 하나만 올림 (다른 엔진은 먼저 내림)
    public func llm(_ model: InstalledAIModel) async throws -> MLXLMCommon.ModelContainer {
        if case .llm(let id) = active, id == model.id, let c = llmContainer { return c }
        unloadAll()
        loading = true
        defer { loading = false }
        usedMLX = true
        MLX.Memory.cacheLimit = 256 * 1024 * 1024
        let c = try await MLXLLM.LLMModelFactory.shared.loadContainer(from: model.folderURL, using: TransformersTokenizerLoader())
        llmContainer = c
        active = .llm(model.id)
        return c
    }

    /// 이미지 생성 전: 언어 모델을 내리고 메모리를 아껴 쓰는 설정
    public func beginDiffusion(_ model: InstalledAIModel) {
        unloadAll()
        usedMLX = true
        MLX.Memory.cacheLimit = 1 * 1024 * 1024
        MLX.Memory.memoryLimit = 3 * 1024 * 1024 * 1024
        active = .diffusion(model.id)
    }

    public func endDiffusion() {
        if usedMLX { MLX.Memory.clearCache() }
        if case .diffusion = active { active = .none }
    }

    // MARK: 메모리 표시

    /// 앱이 실제로 쓰는 메모리 (phys_footprint)
    public static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// 강제 종료 전까지 더 쓸 수 있는 메모리
    public static func availableBytes() -> UInt64 { UInt64(os_proc_available_memory()) }
}
