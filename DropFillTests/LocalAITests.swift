import SwiftData
import XCTest
@testable import DropFill
@testable import LocalAIKit

/// Phase 4 로컬 AI: 시뮬레이터에서는 MLX가 돌지 않아 모델 실행 없이 계산·저장·백업만 검사
@MainActor
final class LocalAITests: XCTestCase {
    func tmpDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func touch(_ d: URL, _ p: String) throws {
        let u = d.appendingPathComponent(p)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: u)
    }

    func testDetectModelKind() throws {
        let llm = try tmpDir()
        try touch(llm, "config.json"); try touch(llm, "tokenizer.json"); try touch(llm, "model.safetensors")
        XCTAssertEqual(ModelRegistryManager.detectKind(llm), .llm)

        let sd = try tmpDir()
        for p in ["unet/config.json", "vae/config.json", "text_encoder/config.json"] { try touch(sd, p) }
        XCTAssertEqual(ModelRegistryManager.detectKind(sd), .sd15)
        try touch(sd, "text_encoder_2/config.json")
        XCTAssertEqual(ModelRegistryManager.detectKind(sd), .sdxlTurbo)

        let junk = try tmpDir()
        try touch(junk, "readme.json")
        XCTAssertNil(ModelRegistryManager.detectKind(junk))
    }

    func testDownloadFileFilter() {
        XCTAssertTrue(ModelRegistryManager.wanted("model-00001-of-00002.safetensors"))
        XCTAssertTrue(ModelRegistryManager.wanted("tokenizer_config.json"))
        XCTAssertTrue(ModelRegistryManager.wanted("tokenizer/merges.txt"))
        XCTAssertFalse(ModelRegistryManager.wanted(".gitattributes"))
        XCTAssertFalse(ModelRegistryManager.wanted("README.md"))
        XCTAssertFalse(ModelRegistryManager.wanted("unet/diffusion_pytorch_model.fp32.safetensors"))
        XCTAssertFalse(ModelRegistryManager.wanted("text_encoder/model.onnx"))
    }

    func testThinkingStrippedAndInstructions() {
        XCTAssertEqual(LocalChatModel.stripThinking("<think>음…</think>\n안녕하세요"), "안녕하세요")
        XCTAssertEqual(LocalChatModel.stripThinking("그냥 답"), "그냥 답")

        let p = ScenarioPreset(title: "테스트")
        p.systemPrompt = "비 오는 서울"
        p.speechStyle = "반말"
        XCTAssertFalse(p.thinking, "Qwen3 생각 모드는 기본 꺼짐")
        XCTAssertEqual(p.temperature, 0.8)
        XCTAssertEqual(p.topP, 0.9)
        XCTAssertEqual(p.repetitionPenalty, 1.12, accuracy: 0.0001)
        XCTAssertEqual(p.maxTokens, 512)
        XCTAssertTrue(p.instructions.contains("비 오는 서울"))
        XCTAssertTrue(p.instructions.contains("반말"))
        XCTAssertTrue(p.instructions.contains("한국어"))
    }

    func testBackupIncludesPresetsAndChats() throws {
        let schema = Schema(PrivateStore.models)
        let a = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let src = a.mainContext
        let p = ScenarioPreset(title: "카페")
        p.temperature = 0.6
        src.insert(p)
        let s = LocalChatSession(title: "첫 대화", presetID: p.id)
        src.insert(s)
        src.insert(LocalChatMessage(sessionID: s.id, role: "user", content: "안녕"))
        let gone = LocalChatSession(title: "휘발", presetID: nil)
        gone.isEphemeral = true
        src.insert(gone)
        src.insert(LocalChatMessage(sessionID: gone.id, role: "user", content: "남기면 안 됨"))
        try src.save()

        let payload = BackupPayload.collect(src)
        XCTAssertEqual(payload.scenarios.count, 1)
        XCTAssertEqual(payload.chatSessions.count, 1, "휘발성 세션은 백업에 넣지 않음")
        XCTAssertEqual(payload.chatMessages.map(\.content), ["안녕"])

        let data = try JSONEncoder().encode(payload)
        let back = try JSONDecoder().decode(BackupPayload.self, from: data)
        let b = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        back.apply(to: b.mainContext, mode: .merge)
        try b.mainContext.save()
        let presets = try b.mainContext.fetch(FetchDescriptor<ScenarioPreset>())
        XCTAssertEqual(presets.first?.title, "카페")
        XCTAssertEqual(presets.first?.temperature, 0.6)
        XCTAssertEqual(try b.mainContext.fetch(FetchDescriptor<LocalChatMessage>()).count, 1)

        // 같은 백업을 한 번 더 병합해도 늘어나지 않음
        back.apply(to: b.mainContext, mode: .merge)
        try b.mainContext.save()
        XCTAssertEqual(try b.mainContext.fetch(FetchDescriptor<ScenarioPreset>()).count, 1)
    }

    func testOldBackupWithoutAIStillDecodes() throws {
        let old = Data(#"{"createdAt":0,"app":"DropFill","cycles":[]}"#.utf8)
        let p = try JSONDecoder().decode(BackupPayload.self, from: old)
        XCTAssertTrue(p.scenarios.isEmpty)
        XCTAssertTrue(p.chatMessages.isEmpty)
    }

    func testCameraEntryUnloadsAI() {
        let m = OnDeviceModelSession.shared
        m.enterFilmCamera()
        XCTAssertEqual(m.active, .filmCamera)
        m.leaveFilmCamera()
        XCTAssertEqual(m.active, .none)
    }
}
