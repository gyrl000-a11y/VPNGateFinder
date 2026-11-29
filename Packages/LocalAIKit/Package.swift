// swift-tools-version: 6.2
import PackageDescription

// 오프라인 온디바이스 AI (로컬 LLM + 이미지 생성). iPhone 18 Pro, iOS 27 전용.
// 모델 가중치는 앱에 넣지 않고 파일 앱에서 가져온 폴더를 쓴다.
let package = Package(
    name: "LocalAIKit",
    platforms: [.iOS("27.0")],
    products: [
        .library(name: "LocalAIKit", targets: ["LocalAIKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMinor(from: "0.33.0")),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.33.0")),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.0"),
        .package(path: "../FilmCameraKit"),
    ],
    targets: [
        // ml-explore/mlx-swift-examples의 StableDiffusion (MIT). 로컬 폴더에서 읽도록 고침
        .target(
            name: "StableDiffusionMLX",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXRandom", package: "mlx-swift"),
            ],
            exclude: ["LICENSE-mlx-swift-examples.txt"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "LocalAIKit",
            dependencies: [
                "StableDiffusionMLX",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "FilmCameraKit", package: "FilmCameraKit"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
