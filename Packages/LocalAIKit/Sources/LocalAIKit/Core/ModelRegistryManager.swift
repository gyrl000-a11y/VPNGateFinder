import Foundation
import SwiftData

/// 모델 폴더 가져오기 · 교체 · 삭제 · (선택) Hugging Face 1회 다운로드
@MainActor
public enum ModelRegistryManager {
    public enum RegistryError: LocalizedError {
        case notAModel(String), copyFailed(String), download(String)
        public var errorDescription: String? {
            switch self {
            case .notAModel(let m): return m
            case .copyFailed(let m): return "복사하지 못했어요: \(m)"
            case .download(let m): return "내려받지 못했어요: \(m)"
            }
        }
    }

    /// 폴더 구성을 보고 종류 판단 (MLX 4-bit LLM / diffusers 형식 SD·SDXL Turbo)
    public static func detectKind(_ dir: URL) -> InstalledAIModel.Kind? {
        let fm = FileManager.default
        func has(_ p: String) -> Bool { fm.fileExists(atPath: dir.appendingPathComponent(p).path) }
        if has("unet/config.json") && has("vae/config.json") && has("text_encoder/config.json") {
            return has("text_encoder_2/config.json") ? .sdxlTurbo : .sd15
        }
        let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        if has("config.json") && (has("tokenizer.json") || has("tokenizer_config.json"))
            && files.contains(where: { $0.hasSuffix(".safetensors") }) {
            return .llm
        }
        return nil
    }

    /// 파일 앱에서 고른 폴더를 Vault/AIModels/<종류>/<UUID>로 복사해 등록
    public static func importFolder(_ src: URL, context ctx: ModelContext) async throws -> InstalledAIModel {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        guard let kind = detectKind(src) else {
            throw RegistryError.notAModel("모델 폴더가 아니에요. LLM은 config.json·tokenizer.json·*.safetensors, 이미지 모델은 unet/·vae/·text_encoder/ 폴더가 있어야 해요.")
        }
        AIPaths.prepare()
        let folder = UUID().uuidString
        let dst = AIPaths.models(kind).appendingPathComponent(folder, isDirectory: true)
        // 수 GB 복사는 메인 스레드 밖에서
        try await Task.detached(priority: .userInitiated) {
            do { try FileManager.default.copyItem(at: src, to: dst) } catch { throw RegistryError.copyFailed(error.localizedDescription) }
        }.value
        AIPaths.protect(dst)
        let size = await Task.detached { AIPaths.size(of: dst) }.value
        let m = InstalledAIModel(name: src.lastPathComponent, kind: kind, folderName: folder, sizeBytes: size)
        if (try? ctx.fetch(FetchDescriptor<InstalledAIModel>()))?.contains(where: { $0.modelKind.isDiffusion == kind.isDiffusion && $0.isActive }) != true {
            m.isActive = true
        }
        ctx.insert(m)
        try ctx.save()
        return m
    }

    /// 같은 종류(언어 / 이미지)에서 하나만 활성
    public static func activate(_ m: InstalledAIModel, context ctx: ModelContext) {
        for o in (try? ctx.fetch(FetchDescriptor<InstalledAIModel>())) ?? [] where o.modelKind.isDiffusion == m.modelKind.isDiffusion {
            o.isActive = o.id == m.id
        }
        try? ctx.save()
    }

    public static func delete(_ m: InstalledAIModel, context ctx: ModelContext) {
        if OnDeviceModelSession.shared.active == .llm(m.id) || OnDeviceModelSession.shared.active == .diffusion(m.id) {
            OnDeviceModelSession.shared.unloadAll()
        }
        try? FileManager.default.removeItem(at: m.folderURL)
        ctx.delete(m)
        try? ctx.save()
    }

    // MARK: Hugging Face 1회 다운로드 (선택, 이후 오프라인)

    struct RepoInfo: Decodable {
        struct Sibling: Decodable { let rfilename: String }
        let siblings: [Sibling]
    }

    static func wanted(_ path: String) -> Bool {
        let lower = path.lowercased()
        if lower.hasPrefix(".") || lower.contains("/.") { return false }
        let exts = [".safetensors", ".json", ".txt", ".jinja", ".model", ".tiktoken"]
        guard exts.contains(where: { lower.hasSuffix($0) }) else { return false }
        // 이미지 모델의 큰 중복 가중치(fp32·onnx·flax)는 건너뜀
        if lower.contains("onnx") || lower.contains("flax") || lower.contains(".fp32.") || lower.contains("non_ema") { return false }
        return true
    }

    /// 예: "mlx-community/Qwen3-4B-4bit"
    public static func download(repo: String, context ctx: ModelContext,
                                progress: @escaping @MainActor (Double, String) -> Void) async throws -> InstalledAIModel {
        let id = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.split(separator: "/").count == 2,
              let api = URL(string: "https://huggingface.co/api/models/\(id)") else {
            throw RegistryError.download("저장소 이름은 '만든이/모델' 형식이어야 해요")
        }
        let (data, resp) = try await URLSession.shared.data(from: api)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let info = try? JSONDecoder().decode(RepoInfo.self, from: data) else {
            throw RegistryError.download("저장소를 찾지 못했어요 (비공개이거나 이름이 틀림)")
        }
        let files = info.siblings.map(\.rfilename).filter(wanted)
        guard !files.isEmpty else { throw RegistryError.download("받을 파일이 없어요") }
        AIPaths.prepare()
        let tmp = AIPaths.modelsRoot.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        for (i, f) in files.enumerated() {
            progress(Double(i) / Double(files.count), f)
            guard let u = URL(string: "https://huggingface.co/\(id)/resolve/main/\(f)") else { continue }
            let (loc, r) = try await URLSession.shared.download(from: u)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw RegistryError.download(f) }
            let dst = tmp.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: loc, to: dst)
        }
        progress(1, "등록 중")
        guard let kind = detectKind(tmp) else {
            try? FileManager.default.removeItem(at: tmp)
            throw RegistryError.notAModel("내려받은 파일이 MLX 모델 형식이 아니에요")
        }
        let folder = UUID().uuidString
        let dst = AIPaths.models(kind).appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.moveItem(at: tmp, to: dst)
        AIPaths.protect(dst)
        let m = InstalledAIModel(name: id, kind: kind, folderName: folder, sizeBytes: AIPaths.size(of: dst))
        ctx.insert(m)
        try ctx.save()
        activate(m, context: ctx)
        return m
    }
}
