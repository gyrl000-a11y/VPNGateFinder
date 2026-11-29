@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import os

/// 미리보기 프레임 한 장을 영상 큐 → 화면 그리기 사이에서 넘겨주는 상자
public final class FrameStore: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var buffer: CVPixelBuffer?
    private var sequence = 0

    func put(_ b: CVPixelBuffer) { lock.withLockUnchecked { buffer = b; sequence &+= 1 } }

    /// 마지막으로 가져간 뒤 새 프레임이 있으면 돌려줌
    func take(after seen: inout Int) -> CVPixelBuffer? {
        lock.withLockUnchecked {
            guard sequence != seen else { return nil }
            seen = sequence
            return buffer
        }
    }

    func clear() { lock.withLockUnchecked { buffer = nil } }
}

/// 화면에 보여 줄 카메라 상태
public struct CameraState: Sendable, Equatable {
    public var running = false
    public var focal: FocalLength = .mm24
    public var aperture: ApertureStop = .auto
    /// 실제 렌즈의 지금 조리개 값
    public var currentFNumber: Float = 0
    public var iso: Float = 0
    public var shutter: Double = 0
    public var exposureBias: Float = 0
    public var whiteBalanceLocked = false
    public var fps: Double = 0
    public var photoWidth: Int32 = 0
    public var photoHeight: Int32 = 0
    public var message: String?

    public static func == (a: CameraState, b: CameraState) -> Bool {
        a.running == b.running && a.focal == b.focal && a.aperture == b.aperture && a.currentFNumber == b.currentFNumber
            && a.iso == b.iso && a.shutter == b.shutter && a.exposureBias == b.exposureBias
            && a.whiteBalanceLocked == b.whiteBalanceLocked && a.fps == b.fps
            && a.photoWidth == b.photoWidth && a.photoHeight == b.photoHeight && a.message == b.message
    }
}

/// iPhone 18 Pro 트리플 48MP + 물리 가변 조리개 캡처 코어. 모든 설정은 sessionQueue 한 줄에서만 바꾼다.
public final class ProCameraSession: NSObject, @unchecked Sendable {
    public let session = AVCaptureSession()
    public let frames = FrameStore()
    let sessionQueue = DispatchQueue(label: "film.session", qos: .userInitiated)
    let videoQueue = DispatchQueue(label: "film.video", qos: .userInteractive)
    let photoOutput = AVCapturePhotoOutput()
    let videoOutput = AVCaptureVideoDataOutput()

    private var input: AVCaptureDeviceInput?
    private(set) var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var inFlight: [Int64: ProRAWCaptureDelegate] = [:]
    private var state = CameraState()
    private var controlActions: ControlActions?

    /// 상태가 바뀔 때 (메인 스레드에서 불림)
    public var onState: (@MainActor @Sendable (CameraState) -> Void)?
    /// 카메라 컨트롤 버튼에서 필름 프리셋을 바꿨을 때
    public var onPresetIndex: (@MainActor @Sendable (Int) -> Void)?
    public var presetTitles: [String] = []

    public override init() { super.init() }

    // MARK: 시작·정지

    public func start(focal: FocalLength = .mm24) {
        sessionQueue.async { [self] in
            if session.inputs.isEmpty { configure(focal) }
            if !session.isRunning { session.startRunning() }
            state.running = session.isRunning
            publish()
        }
    }

    /// 화면을 닫을 때: 세션 정지, 미리보기 프레임 버림
    public func stop() {
        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
            frames.clear()
            state.running = false
            publish()
        }
    }

    private func publish() {
        let s = state
        let cb = onState
        Task { @MainActor in cb?(s) }
    }

    // MARK: 구성

    static func device(for lens: FocalLength.Lens) -> AVCaptureDevice? {
        let type: AVCaptureDevice.DeviceType
        switch lens {
        case .ultraWide: type = .builtInUltraWideCamera
        case .wide: type = .builtInWideAngleCamera
        case .telephoto: type = .builtInTelephotoCamera
        }
        return AVCaptureDevice.default(type, for: .video, position: .back)
    }

    /// 48MP 사진을 지원하는 포맷 중 프레임레이트가 가장 높은 것 (ProMotion 미리보기용, 최대 120)
    static func bestFormat(_ d: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func maxPixels(_ f: AVCaptureDevice.Format) -> Int32 {
            f.supportedMaxPhotoDimensions.map { $0.width * $0.height }.max() ?? 0
        }
        let top = d.formats.map(maxPixels).max() ?? 0
        return d.formats.filter { maxPixels($0) == top }.max { a, b in
            let fa = a.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            let fb = b.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            if fa != fb { return fa < fb }
            return a.formatDescription.dimensions.width < b.formatDescription.dimensions.width
        }
    }

    private func configure(_ focal: FocalLength) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        switchInput(to: focal)
        installControls()
    }

    /// 렌즈 교체 (같은 렌즈 안의 크롭은 줌으로만)
    private func switchInput(to focal: FocalLength) {
        guard let d = Self.device(for: focal.lens) else {
            state.message = "이 렌즈를 찾지 못했어요"
            return
        }
        if device?.uniqueID != d.uniqueID {
            if let i = input { session.removeInput(i) }
            guard let ni = try? AVCaptureDeviceInput(device: d), session.canAddInput(ni) else { return }
            session.addInput(ni)
            input = ni
            device = d
            applyFormat(d)
            attachRotation(d)
        }
        do {
            try d.lockForConfiguration()
            d.videoZoomFactor = min(d.activeFormat.videoMaxZoomFactor, max(1, focal.wideZoom))
            d.unlockForConfiguration()
        } catch {}
        state.focal = focal
        if !focal.supportsAperture { state.aperture = .auto }
        refreshExposureState()
    }

    private func applyFormat(_ d: AVCaptureDevice) {
        guard let f = Self.bestFormat(d) else { return }
        do {
            try d.lockForConfiguration()
            d.activeFormat = f
            let fps = min(120, f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30)
            d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
            d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(max(30, fps / 2)))
            d.unlockForConfiguration()
            state.fps = fps
        } catch {}
        if let dims = f.supportedMaxPhotoDimensions.max(by: { $0.width * $0.height < $1.width * $1.height }) {
            photoOutput.maxPhotoDimensions = dims
            state.photoWidth = dims.width
            state.photoHeight = dims.height
        }
        photoOutput.isAppleProRAWEnabled = photoOutput.isAppleProRAWSupported
        photoOutput.maxPhotoQualityPrioritization = .quality
    }

    /// 수평 기준 촬영 각도를 사진 연결에 실시간 반영 (가로로 찍으면 가로 사진 + 올바른 EXIF)
    private func attachRotation(_ d: AVCaptureDevice) {
        let rc = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)
        rotation = rc
        rotationObservation = rc.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelCapture
            self?.sessionQueue.async {
                guard let self, let conn = self.photoOutput.connection(with: .video),
                      conn.isVideoRotationAngleSupported(angle) else { return }
                conn.videoRotationAngle = angle
            }
        }
    }

    // MARK: 조작

    public func setFocal(_ f: FocalLength) {
        sessionQueue.async { [self] in
            session.beginConfiguration()
            switchInput(to: f)
            session.commitConfiguration()
            if f.lens == .wide, state.aperture != .auto { applyAperture(state.aperture) }
            installControls()
            publish()
        }
    }

    public func setAperture(_ stop: ApertureStop) {
        sessionQueue.async { [self] in
            guard state.focal.supportsAperture else { return }
            state.aperture = stop
            applyAperture(stop)
            refreshExposureState()
            publish()
        }
    }

    public func setExposureBias(_ ev: Float) {
        sessionQueue.async { [self] in
            guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
            let v = min(d.maxExposureTargetBias, max(d.minExposureTargetBias, ev))
            d.setExposureTargetBias(v, completionHandler: nil)
            d.unlockForConfiguration()
            state.exposureBias = v
            publish()
        }
    }

    public func toggleWhiteBalanceLock() {
        sessionQueue.async { [self] in
            guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
            let lock = d.whiteBalanceMode != .locked
            if lock, d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }
            else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
            d.unlockForConfiguration()
            state.whiteBalanceLocked = d.whiteBalanceMode == .locked
            publish()
        }
    }

    /// 화면 좌표(0~1, 세로 기준)로 초점·노출 맞추기
    public func focus(at p: CGPoint) {
        sessionQueue.async { [self] in
            guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
            let sensor = CGPoint(x: p.y, y: 1 - p.x)    // 세로 화면 → 가로 센서 좌표
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = sensor; d.focusMode = .autoFocus }
            if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = sensor; d.exposureMode = .autoExpose }
            d.unlockForConfiguration()
        }
    }

    func refreshExposureState() {
        guard let d = device else { return }
        state.iso = d.iso
        state.shutter = CMTimeGetSeconds(d.exposureDuration)
        state.currentFNumber = d.lensAperture
    }

    // MARK: 촬영

    /// ProRAW 48MP 촬영 → DNG 데이터
    public func capture(flash: Bool) async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            sessionQueue.async { [self] in
                guard let raw = photoOutput.availableRawPhotoPixelFormatTypes
                    .first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) else {
                    c.resume(throwing: ProRAWCaptureDelegate.CaptureError.noProRAW)
                    return
                }
                let s = AVCapturePhotoSettings(rawPixelFormatType: raw)
                s.maxPhotoDimensions = photoOutput.maxPhotoDimensions
                s.photoQualityPrioritization = .quality
                if photoOutput.supportedFlashModes.contains(.on) { s.flashMode = flash ? .on : .off }
                if let conn = photoOutput.connection(with: .video), let rc = rotation,
                   conn.isVideoRotationAngleSupported(rc.videoRotationAngleForHorizonLevelCapture) {
                    conn.videoRotationAngle = rc.videoRotationAngleForHorizonLevelCapture
                }
                let id = s.uniqueID
                let delegate = ProRAWCaptureDelegate { [weak self] result in
                    self?.sessionQueue.async { self?.inFlight[id] = nil }
                    c.resume(with: result)
                }
                inFlight[id] = delegate
                photoOutput.capturePhoto(with: s, delegate: delegate)
            }
        }
    }

    // MARK: 카메라 컨트롤 버튼 (반셔터 스와이프)

    final class ControlActions: @unchecked Sendable {
        weak var owner: ProCameraSession?
        init(_ o: ProCameraSession) { owner = o }
    }

    private func installControls() {
        guard session.supportsControls, let d = device else { return }
        session.beginConfiguration()
        for c in session.controls { session.removeControl(c) }
        let actions = ControlActions(self)
        controlActions = actions

        let focals = FocalLength.allCases
        let focalPicker = AVCaptureIndexPicker("초점거리", symbolName: "camera.aperture",
                                               localizedIndexTitles: focals.map { "\($0.rawValue)mm" })
        focalPicker.selectedIndex = focals.firstIndex(of: state.focal) ?? 1
        focalPicker.setActionQueue(sessionQueue) { i in
            guard let o = actions.owner, focals.indices.contains(i) else { return }
            o.setFocal(focals[i])
        }

        var list: [AVCaptureControl] = []
        if state.focal.supportsAperture {
            let stops = ApertureStop.allCases
            let ap = AVCaptureIndexPicker("조리개", symbolName: "camera.aperture",
                                          localizedIndexTitles: stops.map(\.label))
            ap.selectedIndex = stops.firstIndex(of: state.aperture) ?? 0
            ap.setActionQueue(sessionQueue) { i in
                guard let o = actions.owner, stops.indices.contains(i) else { return }
                o.setAperture(stops[i])
            }
            list.append(ap)
        }
        list.append(AVCaptureSystemExposureBiasSlider(device: d))
        list.append(focalPicker)
        if !presetTitles.isEmpty {
            let pp = AVCaptureIndexPicker("필름", symbolName: "film", localizedIndexTitles: presetTitles)
            pp.setActionQueue(.main) { i in
                guard let o = actions.owner else { return }
                let cb = o.onPresetIndex
                MainActor.assumeIsolated { cb?(i) }
            }
            list.append(pp)
        }
        for c in list where session.canAddControl(c) { session.addControl(c) }
        session.setControlsDelegate(self, queue: sessionQueue)
        session.commitConfiguration()
    }
}

extension ProCameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frames.put(pb)
    }
}

extension ProCameraSession: AVCaptureSessionControlsDelegate {
    public func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    public func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    public func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    public func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

/// ProRAW 한 장을 받는 대리자 (DNG 데이터만 꺼내고 나머지는 버림)
final class ProRAWCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    enum CaptureError: LocalizedError {
        case noProRAW, noData
        var errorDescription: String? {
            self == .noProRAW ? "이 카메라에서 ProRAW를 쓸 수 없어요" : "사진 데이터를 받지 못했어요"
        }
    }

    private let done: @Sendable (Result<Data, Error>) -> Void
    private var raw: Data?
    private var finished = false

    init(_ done: @escaping @Sendable (Result<Data, Error>) -> Void) { self.done = done }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if photo.isRawPhoto, let d = photo.fileDataRepresentation() { raw = d }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        guard !finished else { return }
        finished = true
        if let error { done(.failure(error)) }
        else if let r = raw { done(.success(r)) }
        else { done(.failure(CaptureError.noData)) }
    }
}
