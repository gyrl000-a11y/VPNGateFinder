import ARKit
import AVFoundation
import CoreMotion
import Foundation
import Observation

// 소리·진동 없음: 카메라는 깊이(적외선)만, 오디오 입력은 붙이지 않는다.

/// TrueDepth 적외선 깊이로 화면 위 손을 찾아 정지·스와이프 판별. 0 Lux 암실에서도 동작.
/// TrueDepth는 약 15cm보다 가까우면 깊이를 거의 못 재서(구멍), '화면 위 50cm 안에서 가장 가까운 덩어리'를 손으로 본다.
@MainActor
@Observable
final class TrueDepthHoverController: NSObject, ObservableObject {
    private(set) var running = false
    private(set) var handPresent = false
    private(set) var error: String?
    /// 테스트 화면용: 가장 가까운 물체 거리(cm), 손 좌우 위치(0~1), 받은 깊이 프레임 수
    private(set) var nearestCM: Int?
    private(set) var handX: Double?
    private(set) var frames = 0
    private(set) var lastGesture: HoverGesture?
    private(set) var gestureCount = 0
    @ObservationIgnored var onGesture: ((HoverGesture) -> Void)?
    /// 스와이프 방향이 반대로 잡히면 설정에서 켬
    @ObservationIgnored var flipped = UserDefaults.standard.bool(forKey: "apex.hover.flip")

    @ObservationIgnored private let session = AVCaptureSession()
    @ObservationIgnored private let output = AVCaptureDepthDataOutput()
    /// 깊이만 달면 프레임이 안 오는 경우가 있어 영상 출력도 붙여 둠 (프레임은 버림)
    @ObservationIgnored private let videoOutput = AVCaptureVideoDataOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "apex.depth", qos: .userInteractive)
    @ObservationIgnored private let worker = DepthWorker()

    static var isSupported: Bool {
        AVCaptureDevice.default(.builtInTrueDepthCamera, for: .depthData, position: .front) != nil
    }

    func start() {
        guard !running else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                Task { @MainActor in if ok { self.start() } else { self.error = "카메라 권한이 없어요. 설정 → DropFill → 카메라를 켜 주세요." } }
            }
            return
        default:
            error = "카메라 권한이 없어요. 설정 → DropFill → 카메라를 켜 주세요."
            return
        }
        guard let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .depthData, position: .front),
              let input = try? AVCaptureDeviceInput(device: device) else {
            error = "이 기기에서는 TrueDepth 카메라를 쓸 수 없어요"
            return
        }
        let w = worker, f = flipped, tuning = HoverTuning.load()
        let report: (DepthWorker.Sample) -> Void = { [weak self] s in
            Task { @MainActor in
                guard let self else { return }
                if self.handPresent != s.present { self.handPresent = s.present }
                self.nearestCM = s.nearestCM
                self.handX = s.x
                self.frames = s.frames
                if let g = s.gesture {
                    self.lastGesture = g
                    self.gestureCount += 1
                    self.onGesture?(g)
                }
            }
        }
        // 작업자 설정은 전부 카메라 큐에서 (프레임 처리와 경합하지 않게)
        queue.async { w.flipped = f; w.configure(tuning); w.onSample = report }
        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        session.automaticallyConfiguresApplicationAudioSession = false
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(videoOutput) {
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(worker, queue: queue)
            session.addOutput(videoOutput)
        }
        if session.canAddOutput(output) { session.addOutput(output) }
        // 구멍을 메운 깊이 (가까운 손에서 빈 곳이 줄어듦)
        output.isFilteringEnabled = true
        output.alwaysDiscardsLateDepthData = true
        output.connection(with: .depthData)?.isEnabled = true
        output.setDelegate(worker, callbackQueue: queue)
        // 가장 작은 깊이 해상도·높은 프레임 (손 위치만 필요)
        if let fmt = device.activeFormat.supportedDepthDataFormats
            .filter({ CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16
                    || CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat32 })
            .min(by: { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width
                    < CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }) {
            try? device.lockForConfiguration()
            device.activeDepthDataFormat = fmt
            device.unlockForConfiguration()
        }
        session.commitConfiguration()
        let s = session
        queue.async { s.startRunning() }
        running = true
        error = nil
    }

    func stop() {
        guard running else { return }
        let s = session
        queue.async {
            s.stopRunning()
            for i in s.inputs { s.removeInput(i) }
            for o in s.outputs { s.removeOutput(o) }
        }
        running = false
        handPresent = false
        nearestCM = nil
        handX = nil
    }
}

/// 깊이 프레임 처리 (카메라 큐에서만 실행)
private final class DepthWorker: NSObject, AVCaptureDepthDataOutputDelegate, AVCaptureVideoDataOutputSampleBufferDelegate,
                                 @unchecked Sendable {
    struct Sample { var present: Bool; var x: Double?; var nearestCM: Int?; var frames: Int; var gesture: HoverGesture? }

    var flipped = false
    var onSample: ((Sample) -> Void)?
    private var detector = HoverGestureDetector()
    private var tracker = HoverPresenceTracker()
    private var lastReport = 0.0
    private var frames = 0
    private let start = Date()

    /// 민감도 적용 (카메라 큐에서 부름). 판별 상태도 새로 시작
    func configure(_ t: HoverTuning) {
        detector = HoverGestureDetector()
        tracker = HoverPresenceTracker()
        t.apply(to: &detector, tracker: &tracker)
    }

    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData,
                         timestamp: CMTime, connection: AVCaptureConnection) {
        frames += 1
        let d = depthData.depthDataType == kCVPixelFormatType_DepthFloat32
            ? depthData : depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let map = d.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let row = CVPixelBufferGetBytesPerRow(map)
        let step = max(2, w / 80)
        var points: [(z: Float, y: Int)] = []
        points.reserveCapacity((w / step + 1) * (h / step + 1))
        var samples = 0
        for y in stride(from: 0, to: h, by: step) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
            for x in stride(from: 0, to: w, by: step) {
                samples += 1
                let z = line[x]
                if z.isFinite && z > 0.05 && z < 0.60 { points.append((z, y)) }
            }
        }
        let t = Date().timeIntervalSince(start)
        let r = tracker.feed(t: t, points: points.map { (Double($0.z), Double($0.y) / Double(max(h - 1, 1))) },
                             samples: samples)
        // 세로로 든 폰: 센서의 세로축(행)이 화면의 가로축
        let x = r.present ? (flipped ? 1 - r.x : r.x) : nil
        let g = detector.feed(t: t, x: x)
        // 화면 갱신은 1초에 10번까지만 (제스처는 바로)
        if g != nil || t - lastReport > 0.1 {
            lastReport = t
            onSample?(Sample(present: r.present, x: x, nearestCM: r.nearest.map { Int($0 * 100) }, frames: frames, gesture: g))
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {}
}

/// 폰을 매트리스에 두면 100Hz 흔들림에서 실제 움직임 속도(BPM)를 잼
@MainActor
@Observable
final class MattressCadenceMonitor: ObservableObject {
    private(set) var running = false
    private(set) var bpm: Double?
    @ObservationIgnored var onCadence: ((Double?) -> Void)?
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    @ObservationIgnored private let buffer = CadenceBuffer()

    static var isSupported: Bool { CMMotionManager().isDeviceMotionAvailable }

    func start() {
        guard !running, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 100
        let buf = buffer
        motion.startDeviceMotionUpdates(to: queue) { [weak self] m, _ in
            guard let a = m?.userAcceleration else { return }
            let mag = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            if let result = buf.add(mag) {
                Task { @MainActor in
                    self?.bpm = result
                    self?.onCadence?(result)
                }
            }
        }
        running = true
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        running = false
        bpm = nil
    }
}

/// 최근 5.12초(512개) 모으고 0.5초마다 계산
private final class CadenceBuffer: @unchecked Sendable {
    private var samples: [Double] = []
    private var sinceLast = 0

    /// 0.5초마다 BPM(또는 측정 불가) 하나를 돌려줌. 계산 차례가 아니면 nil
    func add(_ v: Double) -> Double?? {
        samples.append(v)
        if samples.count > 512 { samples.removeFirst(samples.count - 512) }
        sinceLast += 1
        guard sinceLast >= 50, samples.count >= 256 else { return nil }
        sinceLast = 0
        return .some(CadenceMath.dominantBPM(samples)?.bpm)
    }
}

/// TrueDepth 얼굴 추적으로 화면 위쪽 모서리를 1.5초 바라보면 입력 (에어 호버와 동시에 못 씀)
@MainActor
@Observable
final class GazeDwellController: NSObject, ARSessionDelegate, ObservableObject {
    private(set) var running = false
    private(set) var zone: GazeDwellDetector.Zone = .none
    @ObservationIgnored var onDwell: ((GazeDwellDetector.Zone) -> Void)?
    @ObservationIgnored private let session = ARSession()
    @ObservationIgnored private var detector = GazeDwellDetector()
    @ObservationIgnored private let start = Date()
    @ObservationIgnored var flipped = UserDefaults.standard.bool(forKey: "apex.hover.flip")

    static var isSupported: Bool { ARFaceTrackingConfiguration.isSupported }

    func begin() {
        guard !running, Self.isSupported else { return }
        session.delegate = self
        let cfg = ARFaceTrackingConfiguration()
        cfg.providesAudioData = false
        session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
        running = true
    }

    func end() {
        session.pause()
        running = false
        zone = .none
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        guard let face = anchors.compactMap({ $0 as? ARFaceAnchor }).first else { return }
        let p = face.lookAtPoint
        let x = Double(p.x), y = Double(p.y)
        Task { @MainActor in self.update(x: x, y: y) }
    }

    private func update(x: Double, y: Double) {
        var z: GazeDwellDetector.Zone = .none
        if y > 0.06 {
            let left = flipped ? x < -0.05 : x > 0.05
            let right = flipped ? x > 0.05 : x < -0.05
            z = left ? .topLeft : right ? .topRight : .none
        }
        if z != zone { zone = z }
        if let fired = detector.feed(t: Date().timeIntervalSince(start), zone: z) { onDwell?(fired) }
    }
}
