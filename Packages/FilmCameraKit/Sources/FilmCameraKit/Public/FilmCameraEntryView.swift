import SwiftUI

/// 호스트 앱의 단일 진입 뷰. fullScreenCover로 띄우고, 닫히면 세션·GPU 힙을 바로 해제한다.
public struct FilmCameraEntryView: View {
    @State private var controller: FilmCameraController?
    private let storage: FilmStorageBridge
    private let onClose: () -> Void

    public init(storage: FilmStorageBridge, onClose: @escaping () -> Void) {
        self.storage = storage
        self.onClose = onClose
    }

    public var body: some View {
        Group {
            if !HardwareCapabilityGuard.isSupported {
                ContentUnavailableView {
                    Label("이 기기에서는 쓸 수 없어요", systemImage: "camera.aperture")
                } description: {
                    Text("필름 카메라는 물리 가변 조리개와 48MP ProRAW가 있는 iPhone 18 Pro 전용이에요.")
                } actions: {
                    Button("닫기") { onClose() }.buttonStyle(.glass)
                }
            } else if let c = controller {
                FilmCameraScreen(c: c, onClose: onClose)
            } else {
                Color.black.ignoresSafeArea()
            }
        }
        .task {
            guard HardwareCapabilityGuard.isSupported, controller == nil else { return }
            let c = FilmCameraController(storage: storage)
            controller = c
            await c.open()
        }
        .onDisappear {
            controller?.close()
            controller = nil
        }
    }
}
