@preconcurrency import AVFoundation
import Foundation

/// iOS 27 물리 가변 조리개 제어.
/// 조리개만 고정하고 셔터·ISO는 자동(조리개 우선)으로 둔다:
/// `setExposureModeCustom(lensAperture:duration:iso:)` + 자동 상수.
extension ProCameraSession {
    func applyAperture(_ stop: ApertureStop) {
        guard let d = device, state.focal.supportsAperture else { return }
        do {
            try d.lockForConfiguration()
        } catch {
            return
        }
        defer { d.unlockForConfiguration() }
        let f = stop.fNumber ?? AVCaptureDevice.autoLensAperture
        let duration = AVCaptureDevice.autoExposureDuration
        let iso = AVCaptureDevice.autoISO
        guard d.activeFormat.supportsExposureModeCustom(lensAperture: f, duration: duration, iso: iso) else {
            state.message = "이 렌즈 모드에서는 \(stop.label)를 쓸 수 없어요"
            return
        }
        d.setExposureModeCustom(lensAperture: f, duration: duration, iso: iso, completionHandler: nil)
        state.message = nil
    }
}

/// 진입 전 1회: 물리 가변 조리개 + 48MP ProRAW가 있는 기기(iPhone 18 Pro)인지
public enum HardwareCapabilityGuard {
    public static let isSupported: Bool = {
        guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let f = ProCameraSession.bestFormat(d) else { return false }
        let variableAperture = f.maxLensAperture - f.minLensAperture > 0.5
        let has48MP = f.supportedMaxPhotoDimensions.contains { Int($0.width) * Int($0.height) >= 40_000_000 }
        return variableAperture && has48MP
    }()
}
