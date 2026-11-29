import CoreGraphics
import Foundation
import ImageIO
import MLX
import UniformTypeIdentifiers

/// DropFill용: 로컬 폴더(diffusers 형식) 모델로 한 장 생성 → 10-bit HEIC 데이터.
/// Swift 5 모드 타깃 안에서 MLXArray를 다 처리하고, 밖으로는 Sendable 값만 내보낸다.
public enum LocalDiffusionRunner {
    public struct Request: Sendable {
        public var folder: URL
        public var sdxl: Bool
        public var prompt: String
        public var negativePrompt: String
        public var steps: Int
        public var cfgWeight: Float
        public var width: Int
        public var height: Int
        public var seed: UInt64
        public var conserveMemory: Bool

        public init(folder: URL, sdxl: Bool, prompt: String, negativePrompt: String, steps: Int,
                    cfgWeight: Float, width: Int, height: Int, seed: UInt64, conserveMemory: Bool) {
            self.folder = folder
            self.sdxl = sdxl
            self.prompt = prompt
            self.negativePrompt = negativePrompt
            self.steps = steps
            self.cfgWeight = cfgWeight
            self.width = width
            self.height = height
            self.seed = seed
            self.conserveMemory = conserveMemory
        }
    }

    public struct Output: @unchecked Sendable {
        public let image: CGImage
        public let heic: Data
    }

    public enum RunnerError: LocalizedError {
        case encode, empty
        public var errorDescription: String? {
            self == .encode ? "이미지를 저장 형식으로 바꾸지 못했어요" : "생성 결과가 비었어요"
        }
    }

    /// 단계 진행: (지금 단계, 전체 단계)
    public static func run(_ r: Request, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Output {
        let config = r.sdxl ? StableDiffusionConfiguration.presetSDXLTurbo
                            : StableDiffusionConfiguration.presetStableDiffusion21Base
        // SDXL은 UNet이 커서 8-bit 양자화로 올림 (메모리 약 절반)
        let container = try ModelContainer<TextToImageGenerator>.createTextToImageGenerator(
            client: HubClient(root: r.folder), configuration: config,
            loadConfiguration: LoadConfiguration(float16: true, quantize: r.sdxl))
        await container.setConserveMemory(r.conserveMemory)

        var p = config.defaultParameters()
        p.prompt = r.prompt
        p.negativePrompt = r.negativePrompt
        p.steps = max(1, r.steps)
        p.cfgWeight = r.cfgWeight
        p.seed = r.seed
        // 잠재 공간은 1/8 크기, 8의 배수로 맞춤
        p.latentSize = [max(32, r.height / 8), max(32, r.width / 8)]
        let params = p
        let total = params.steps

        let img: CGImage = try await container.performTwoStage { generator in
            (generator.detachedDecoder(), generator.generateLatents(parameters: params))
        } second: { decoder, latents in
            var last: MLXArray?
            for (i, xt) in latents.enumerated() {
                last = nil
                eval(xt)
                last = xt
                progress(i + 1, total)
            }
            guard let last else { throw RunnerError.empty }
            let raster = (decoder(last) * 255).asType(.uint8)
            eval(raster)
            return Image(raster[0]).asCGImage()
        }

        MLX.Memory.clearCache()
        return Output(image: img, heic: try heic(img))
    }

    /// HEIC (sRGB 8-bit 원본 그대로)
    public static func heic(_ img: CGImage, quality: Double = 0.92) throws -> Data {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else {
            throw RunnerError.encode
        }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw RunnerError.encode }
        return data as Data
    }
}
