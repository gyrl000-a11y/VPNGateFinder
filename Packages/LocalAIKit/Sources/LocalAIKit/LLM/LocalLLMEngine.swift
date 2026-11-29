import Foundation
import MLXLMCommon
import Observation
import SwiftData

/// 화면에 보이는 대화 한 줄 (휘발성 모드에서는 DB에 안 남음)
public struct ChatLine: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var role: String          // user / assistant
    public var content: String
    public var imageFileName: String?
}

/// 오프라인 LLM 대화 (교체형 모델, Qwen3 생각 모드 기본 끔, 토큰 스트리밍)
@MainActor
@Observable
public final class LocalChatModel {
    public private(set) var lines: [ChatLine] = []
    public private(set) var streaming = false
    public var error: String?
    public var ephemeral: Bool

    let session: LocalChatSession?
    let preset: ScenarioPreset?
    let model: InstalledAIModel
    @ObservationIgnored private let ctx: SwiftData.ModelContext
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(model: InstalledAIModel, preset: ScenarioPreset?, session: LocalChatSession?, ephemeral: Bool, context: SwiftData.ModelContext) {
        self.model = model
        self.preset = preset
        self.session = session
        self.ephemeral = ephemeral
        ctx = context
        if let s = session, !ephemeral {
            let sid = s.id
            let msgs = (try? context.fetch(FetchDescriptor<LocalChatMessage>(
                predicate: #Predicate { $0.sessionID == sid }, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
            lines = msgs.map { ChatLine(id: $0.id, role: $0.role, content: $0.content, imageFileName: $0.linkedImageFileName) }
        }
    }

    var parameters: GenerateParameters {
        GenerateParameters(maxTokens: preset?.maxTokens ?? 512,
                           temperature: preset?.temperature ?? 0.8,
                           topP: preset?.topP ?? 0.9,
                           repetitionPenalty: preset?.repetitionPenalty ?? 1.12)
    }

    /// Qwen3 채팅 템플릿의 생각(thinking) 모드: 기본 끔 → 바로 답이 흘러나옴
    var context: [String: any Sendable] { ["enable_thinking": preset?.thinking ?? false] }

    /// 지금까지의 줄로 세션을 새로 만든다 (재생성·수정·되돌리기 뒤에도 정확한 이력)
    private func makeSession(_ container: MLXLMCommon.ModelContainer, history: [ChatLine]) -> ChatSession {
        let h: [Chat.Message] = history.map { $0.role == "user" ? .user($0.content) : .assistant($0.content) }
        return ChatSession(container, instructions: preset?.instructions, history: h,
                           generateParameters: parameters, additionalContext: context)
    }

    public func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !streaming else { return }
        let history = lines
        lines.append(ChatLine(role: "user", content: t))
        persist(lines[lines.count - 1])
        generate(prompt: t, history: history)
    }

    private func generate(prompt: String, history: [ChatLine]) {
        streaming = true
        error = nil
        lines.append(ChatLine(role: "assistant", content: ""))
        let lineID = lines[lines.count - 1].id
        task = Task {
            defer {
                streaming = false
                if let l = lines.first(where: { $0.id == lineID }) { persist(l) }
            }
            do {
                let c = try await OnDeviceModelSession.shared.llm(model)
                let s = makeSession(c, history: history)
                for try await chunk in s.streamResponse(to: prompt) {
                    if Task.isCancelled { break }
                    // 휘발성 모드에서 화면을 나가 줄이 지워졌으면 그만
                    guard let i = lines.firstIndex(where: { $0.id == lineID }) else { break }
                    lines[i].content += chunk
                }
                if let i = lines.firstIndex(where: { $0.id == lineID }) {
                    lines[i].content = Self.stripThinking(lines[i].content)
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// 생각 모드를 켰을 때 <think>…</think> 부분은 따로 보이지 않게
    static func stripThinking(_ s: String) -> String {
        guard let r = s.range(of: "</think>") else { return s }
        return String(s[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func stop() { task?.cancel() }

    /// 직전 AI 답을 지우고 다시 생성
    public func regenerate() {
        guard !streaming, let last = lines.last, last.role == "assistant",
              let u = lines.dropLast().last, u.role == "user" else { return }
        remove(last)
        let history = Array(lines.dropLast())
        generate(prompt: u.content, history: history)
    }

    /// 직전 AI 답 직접 고치기
    public func edit(_ line: ChatLine, to text: String) {
        guard let i = lines.firstIndex(where: { $0.id == line.id }) else { return }
        lines[i].content = text
        persist(lines[i])
    }

    /// 마지막 사용자 질문과 그 답을 되돌림
    public func undoTurn() {
        guard !streaming else { return }
        if lines.last?.role == "assistant", let l = lines.last { remove(l) }
        if lines.last?.role == "user", let l = lines.last { remove(l) }
    }

    public func attachImage(_ fileName: String, to line: ChatLine) {
        guard let i = lines.firstIndex(where: { $0.id == line.id }) else { return }
        lines[i].imageFileName = fileName
        persist(lines[i])
    }

    private func remove(_ line: ChatLine) {
        lines.removeAll { $0.id == line.id }
        guard !ephemeral else { return }
        let id = line.id
        if let m = try? ctx.fetch(FetchDescriptor<LocalChatMessage>(predicate: #Predicate { $0.id == id })).first {
            ctx.delete(m)
            try? ctx.save()
        }
    }

    private func persist(_ line: ChatLine) {
        guard !ephemeral, let s = session else { return }
        let id = line.id
        let m = (try? ctx.fetch(FetchDescriptor<LocalChatMessage>(predicate: #Predicate { $0.id == id })).first) ?? {
            let n = LocalChatMessage(sessionID: s.id, role: line.role, content: line.content)
            n.id = line.id
            ctx.insert(n)
            return n
        }()
        m.content = line.content
        m.linkedImageFileName = line.imageFileName
        s.updatedAt = Date()
        if s.title.isEmpty, line.role == "user" { s.title = String(line.content.prefix(30)) }
        try? ctx.save()
    }

    /// 휘발성 모드: 화면을 나가면 메모리에서 바로 지움
    public func discardIfEphemeral() {
        stop()
        if ephemeral { lines.removeAll() }
    }

    // MARK: 장면 → 이미지 프롬프트

    /// 현재 LLM에 한 줄짜리 영어 이미지 프롬프트를 만들게 함
    public func scenePrompt(for line: ChatLine) async throws -> String {
        let c = try await OnDeviceModelSession.shared.llm(model)
        let s = ChatSession(c, instructions: """
            You write prompts for Stable Diffusion. Reply with ONE line of comma-separated English tags and short phrases \
            describing the scene's subject, setting, lighting, mood and camera framing. No explanations.
            """, generateParameters: GenerateParameters(maxTokens: 120, temperature: 0.6, topP: 0.9),
                            additionalContext: ["enable_thinking": false])
        let out = try await s.respond(to: "Scene:\n" + line.content)
        let clean = Self.stripThinking(out).replacingOccurrences(of: "\n", with: " ")
        return clean.trimmingCharacters(in: CharacterSet(charactersIn: " \"'`"))
    }
}
