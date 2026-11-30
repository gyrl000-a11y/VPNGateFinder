import ARKit
import AVFoundation
import CoreMotion
import Foundation
import Observation

// 소리·진동 없음: 카메라는 깊이(적외선)만, 오디오 입력은 붙이지 않는다.

/// TrueDepth 적외선 깊이로 화면 위 8~25cm 손을 찾아 정지·스와이프 판별. 0 Lux 암실에서도 동작.
@MainActor
@Observable
final class TrueDepthHoverController: NSObject, ObservableObject {
    private(set) var running = false
    private(set) var handPresent = false
    private(set) var error: String?
    @ObservationIgnored var onGesture: ((HoverGesture) -> Void)?
    /// 스와이프 방향이 반대로 잡히면 설정에서 켬
    @ObservationIgnored var flipped = UserDefaults.standard.bool(forKey: "apex.hover.flip")

    @ObservationIgnored private let session = AVCaptureSession()
    @ObservationIgnored private let output = AVCaptureDepthDataOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "apex.depth", qos: .userInteractive)
    @ObservationIgnored private let worker = DepthWorker()

    static var isSupported: Bool {
        AVCaptureDevice.default(.builtInTrueDepthCamera, for: .depthData, position: .front) != nil
    }

    func start() {
        guard !running else { return }
        guard let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .depthData, position: .front),
              let input = try? AVCaptureDeviceInput(device: device) else {
            error = "이 기기에서는 TrueDepth 카메라를 쓸 수 없어요"
            return
        }
        worker.flipped = flipped
        worker.onSample = { [weak self] present, gesture in
            Task { @MainActor in
                guard let self else { return }
                if self.handPresent != present { self.handPresent = present }
                if let gesture { self.onGesture?(gesture) }
            }
        }
        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        session.automaticallyConfiguresApplicationAudioSession = false
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        output.isFilteringEnabled = false
        output.alwaysDiscardsLateDepthData = true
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
    }
}

/// 깊이 프레임 처리 (카메라 큐에서만 실행)
private final class DepthWorker: NSObject, AVCaptureDepthDataOutputDelegate, @unchecked Sendable {
    var flipped = false
    var onSample: ((Bool, HoverGesture?) -> Void)?
    private var detector = HoverGestureDetector()
    private var lastPresent = false
    private let start = Date()

    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData,
                         timestamp: CMTime, connection: AVCaptureConnection) {
        let d = depthData.depthDataType == kCVPixelFormatType_DepthFloat32
            ? depthData : depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let map = d.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let row = CVPixelBufferGetBytesPerRow(map)
        var hits = 0, sumRow = 0.0, samples = 0
        let step = max(2, w / 80)
        for y in stride(from: 0, to: h, by: step) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
            for x in stride(from: 0, to: w, by: step) {
                samples += 1
                let z = line[x]
                if z.isFinite && z >= 0.08 && z <= 0.25 {
                    hits += 1
                    sumRow += Double(y)
                }
            }
        }
        // 세로로 든 폰: 센서의 세로축(행)이 화면의 가로축
        let present = samples > 0 && Double(hits) / Double(samples) > 0.02
        var x: Double?
        if present {
            let v = sumRow / Double(hits) / Double(max(h - 1, 1))
            x = flipped ? 1 - v : v
        }
        let t = Date().timeIntervalSince(start)
        let g = detector.feed(t: t, x: x)
        if present != lastPresent || g != nil {
            lastPresent = present
            onSample?(present, g)
        }
    }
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
