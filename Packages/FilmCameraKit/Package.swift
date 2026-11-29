// swift-tools-version: 6.2
import PackageDescription

// iPhone 18 Pro 전용 필름 카메라 모듈. iOS 27 고정, Swift 6 엄격한 동시성.
let package = Package(
    name: "FilmCameraKit",
    platforms: [.iOS("27.0")],
    products: [
        .library(name: "FilmCameraKit", targets: ["FilmCameraKit"]),
    ],
    targets: [
        .target(
            name: "FilmCameraKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
