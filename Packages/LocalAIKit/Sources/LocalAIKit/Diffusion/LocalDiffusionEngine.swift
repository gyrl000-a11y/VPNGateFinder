import CoreGraphics
import ImageIO
import FilmCameraKit
import Foundation
import Observation
import StableDiffusionMLX
import SwiftData

/// 로컬 이미지 생성 설정 (모델 종류별 기본값)
public struct DiffusionSettings: Equatable, Sendable {
    public var prompt = ""
    public var negativePrompt = "lowres, blurry, bad anatomy, extra fingers, watermark, text"
    public var steps = 20
    public var cfgWeight: Float = 7.5
    public var width = 512
    public var height = 512
    public var seed: UInt64?
    public var conserveMemory = true

    public init() {}

    public static func defaults(for kind: InstalledAIModel.Kind) -> DiffusionSettings {
        var s = DiffusionSettings()
        if kind == .sdxlTurbo {
            s.steps = 2
            s.cfgWeight = 0
            s.negativePrompt = ""
        }
        return s
    }
}

/// 이미지 생성 → 보관함(Vault/Generated)에 HEIC로 바로 저장
@MainActor
@Observable
public final class LocalDiffusionEngine {
    public private(set) var running = false
    public private(set) var step = 0
    public private(set) var totalSteps = 0
    public private(set) var lastImage: CGImage?
    public private(set) var lastItem: GeneratedImageItem?
    public var error: String?

    @ObservationIgnored private var task: Task<Void, Never>?

    public init() {}

    public var progress: Double { totalSteps == 0 ? 0 : Double(step) / Double(totalSteps) }

    public func generate(model: InstalledAIModel, settings s: DiffusionSettings, context ctx: ModelContext) {
        guard !running, model.modelKind.isDiffusion else { return }
        let prompt = s.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { error = "프롬프트를 입력해 주세요"; return }
        running = true
        error = nil
        step = 0
        totalSteps = s.steps
        let seed = s.seed ?? UInt64.random(in: 0..<UInt64(UInt32.max))
        let w = s.width, h = s.height
        let req = LocalDiffusionRunner.Request(
            folder: model.folderURL, sdxl: model.modelKind == .sdxlTurbo, prompt: prompt,
            negativePrompt: s.negativePrompt, steps: s.steps, cfgWeight: s.cfgWeight,
            width: w, height: h, seed: seed, conserveMemory: s.conserveMemory)
        let modelName = model.name
        OnDeviceModelSession.shared.beginDiffusion(model)

        task = Task {
            defer {
                running = false
                OnDeviceModelSession.shared.endDiffusion()
            }
            do {
                let out = try await Task.detached(priority: .userInitiated) {
                    try await LocalDiffusionRunner.run(req) { i, n in
                        Task { @MainActor [weak self] in
                            self?.step = i
                            self?.totalSteps = n
                        }
                    }
                }.value
                lastImage = out.image
                lastItem = try Self.save(out.heic, prompt: prompt, negative: s.negativePrompt,
                                         model: modelName, seed: seed, width: w, height: h, context: ctx)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    public func cancel() { task?.cancel() }

    /// 보관함 폴더에 저장 (iCloud 백업 제외, 잠금 중 읽기 불가)
    static func save(_ heic: Data, prompt: String, negative: String, model: String, seed: UInt64, width: Int, height: Int,
                     context ctx: ModelContext) throws -> GeneratedImageItem {
        AIPaths.prepare()
        let name = "gen-\(UUID().uuidString).heic"
        let url = AIPaths.generated.appendingPathComponent(name)
        try heic.write(to: url, options: [.atomic, .completeFileProtection])
        AIPaths.protect(url)
        let item = GeneratedImageItem(fileName: name, prompt: prompt, negativePrompt: negative,
                                      modelName: model, seed: seed, width: width, height: height)
        ctx.insert(item)
        try ctx.save()
        return item
    }

    /// 생성 이미지에 필름 카메라 프리셋 현상을 입혀 새 항목으로 저장
    public static func applyFilm(_ item: GeneratedImageItem, preset: FilmPreset, context ctx: ModelContext) async throws -> GeneratedImageItem {
        guard let src = CGImageSourceCreateWithURL(item.fileURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw LocalDiffusionRunner.RunnerError.encode
        }
        OnDeviceModelSession.shared.unloadAll()
        let pipeline = try A20FilmPipeline()
        defer { pipeline.release() }
        let data = try await pipeline.develop(image: cg, preset: preset)
        return try save(data, prompt: item.prompt + " · " + preset.name, negative: item.negativePrompt,
                        model: item.modelName, seed: item.seed, width: item.width, height: item.height, context: ctx)
    }
}

