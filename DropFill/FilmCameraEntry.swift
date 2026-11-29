import AppIntents
import FilmCameraKit
import Observation
import SwiftUI

/// 카메라 열기 요청 (탭·액션 버튼·Siri 단축어가 같이 씀)
@MainActor
@Observable
final class CameraRouter {
    static let shared = CameraRouter()
    var presented = false

    /// 커스텀 필름 프리셋은 앱 샌드박스 JSON 하나에
    static let storage = FileFilmStorage(directory:
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FilmCamera", isDirectory: true))
}

/// 필름 카메라를 바로 여는 앱 인텐트 — 액션 버튼·Siri·단축어에 지정 (확장 타깃 없이, 앱 ID 추가 소모 없음)
struct OpenFilmCameraIntent: AppIntent {
    static var title: LocalizedStringResource { "필름 카메라 열기" }
    static var description: IntentDescription { IntentDescription("DropFill 필름 카메라를 바로 열어요.") }
    static var openAppWhenRun: Bool { true }

    @MainActor
    func perform() async throws -> some IntentResult {
        CameraRouter.shared.presented = true
        return .result()
    }
}

struct DropFillShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenFilmCameraIntent(),
                    phrases: ["\(.applicationName) 필름 카메라", "\(.applicationName)로 필름 사진 찍기"],
                    shortTitle: "필름 카메라",
                    systemImageName: "camera.aperture")
    }
}
