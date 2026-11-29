import CoreHaptics
import Foundation
import ImageIO
import Observation
@preconcurrency import Photos
import UIKit

/// 카메라 화면의 두뇌: 세션·현상·저장·프리셋을 묶는다
@MainActor
@Observable
public final class FilmCameraController {
    public let session = ProCameraSession()
    public let orientation = OrientationMonitor()
    let storage: FilmStorageBridge
    private(set) var pipeline: A20FilmPipeline?

    public private(set) var state = CameraState()
    public private(set) var customPresets: [FilmPreset] = []
    public var presetID: UUID = FilmPreset.builtIns[0].id
    public var flash = false
    public var grid = true
    public var clean = false
    /// 다중 노출 블렌드 (nil = 끔). 0 반반, 1 스크린, 2 곱하기, 3 밝게, 4 어둡게, 5 오버레이, 6 더하기
    public var doubleExposureMode: Int?
    public var swirl: Float = 0
    public private(set) var developing = 0
    public private(set) var lastThumbnail: UIImage?
    public private(set) var waitingSecondExposure = false
    public var message: String?

    public static let maxInFlight = 2

    @ObservationIgnored private var haptics: CHHapticEngine?

    public init(storage: FilmStorageBridge) {
        self.storage = storage
    }

    public var presets: [FilmPreset] { FilmPreset.builtIns + customPresets }
    public var preset: FilmPreset { presets.first { $0.id == presetID } ?? FilmPreset.builtIns[0] }

    // MARK: 열기·닫기 (진입 때 힙 확보, 나갈 때 바로 해제)

    public func open() async {
        do {
            let p = try A20FilmPipeline()
            try p.prepareHeap()
            pipeline = p
        } catch {
            message = error.localizedDescription
            return
        }
        customPresets = (try? await storage.loadCustomPresets()) ?? []
        session.presetTitles = presets.map(\.name)
        session.onState = { [weak self] s in self?.state = s }
        session.onPresetIndex = { [weak self] i in
            guard let self, self.presets.indices.contains(i) else { return }
            self.select(self.presets[i])
        }
        orientation.start()
        haptics = try? CHHapticEngine()
        try? await haptics?.start()
        session.start()
        if preset.preferredAperture != .auto { session.setAperture(preset.preferredAperture) }
    }

    public func close() {
        session.stop()
        orientation.stop()
        haptics?.stop()
        haptics = nil
        pipeline?.release()
        pipeline = nil
    }

    // MARK: 조작

    public func select(_ p: FilmPreset) {
        presetID = p.id
        if p.preferredAperture != .auto, state.focal.supportsAperture { setAperture(p.preferredAperture) }
    }

    public func setAperture(_ stop: ApertureStop) {
        session.setAperture(stop)
        apertureClick()
    }

    public func setFocal(_ f: FocalLength) { session.setFocal(f) }

    /// 실제 6매 조리개 링이 도는 느낌의 미세한 클릭 6번
    func apertureClick() {
        guard let h = haptics else { return }
        let events = (0..<6).map { i in
            CHHapticEvent(eventType: .hapticTransient,
                          parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35),
                                       CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.9)],
                          relativeTime: Double(i) * 0.022)
        }
        if let pattern = try? CHHapticPattern(events: events, parameters: []),
           let player = try? h.makePlayer(with: pattern) {
            try? player.start(atTime: CHHapticTimeImmediate)
        }
    }

    public func saveCustom(_ p: FilmPreset) async {
        if let i = customPresets.firstIndex(where: { $0.id == p.id }) { customPresets[i] = p } else { customPresets.append(p) }
        presetID = p.id
        session.presetTitles = presets.map(\.name)
        do { try await storage.saveCustomPresets(customPresets) } catch { message = "프리셋 저장 실패" }
    }

    public func deleteCustom(_ p: FilmPreset) async {
        customPresets.removeAll { $0.id == p.id }
        if presetID == p.id { presetID = FilmPreset.builtIns[0].id }
        try? await storage.saveCustomPresets(customPresets)
    }

    // MARK: 촬영 → 현상 → 사진 앱

    public var canShoot: Bool { developing < Self.maxInFlight && pipeline != nil }

    public func shoot() async {
        guard canShoot, let pipeline else { return }
        developing += 1
        defer { developing -= 1 }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        do {
            let dng = try await session.capture(flash: flash)
            var o = A20FilmPipeline.DevelopOptions(preset: preset)
            o.swirl = swirl
            o.doubleExposureMode = doubleExposureMode
            // GPU 현상은 메인 스레드 밖에서 (최대 2장 동시)
            let heif = try await Task.detached(priority: .userInitiated) {
                try await pipeline.develop(dng: dng, options: o)
            }.value
            if heif.isEmpty {
                waitingSecondExposure = true
                message = "첫 번째 노출을 담았어요. 한 번 더 찍으면 겹쳐요"
                return
            }
            waitingSecondExposure = false
            try await Self.saveToPhotos(heif)
            lastThumbnail = Self.thumbnail(heif)
        } catch {
            message = error.localizedDescription
        }
    }

    static func saveToPhotos(_ data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "film", code: 1, userInfo: [NSLocalizedDescriptionKey: "사진 앱에 저장할 권한이 없어요 (설정 → 개인정보 보호 → 사진)"])
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    /// 저장한 HEIF에서 작은 썸네일만 빠르게 (전체 디코딩 없이)
    static func thumbnail(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 240,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    public func cancelDoubleExposure() {
        pipeline?.clearFirstExposure()
        waitingSecondExposure = false
    }
}
