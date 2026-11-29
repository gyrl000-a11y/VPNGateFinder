import CoreMotion
import Foundation
import Observation

/// 화면 회전 잠금과 상관없이 중력 센서로 기울기를 본다.
/// 뷰파인더·셔터 위치는 세로로 고정하고, 아이콘·글자만 이 각도로 돌린다 (회전 깜빡임 없음).
public enum DeviceTilt: Sendable, Equatable {
    case portrait, landscapeLeft, landscapeRight, upsideDown

    /// 아이콘을 돌릴 각도 (도)
    public var iconAngle: Double {
        switch self {
        case .portrait: return 0
        case .landscapeLeft: return 90
        case .landscapeRight: return -90
        case .upsideDown: return 180
        }
    }

    public var isLandscape: Bool { self == .landscapeLeft || self == .landscapeRight }

    /// 진입 ±58°, 복귀 ±35° (경계에서 떨리지 않게)
    public static let enterAngle = 58.0
    public static let exitAngle = 35.0

    /// 중력 벡터(x, y)로 다음 상태 결정. 지금 상태에 따라 경계값이 달라지는 히스테리시스
    public static func next(from current: DeviceTilt, gravityX x: Double, gravityY y: Double) -> DeviceTilt {
        guard x * x + y * y > 0.04 else { return current }        // 거의 평평하면 그대로
        // 0° = 세로, +90° = 왼쪽으로 눕힘, -90° = 오른쪽으로 눕힘
        let roll = atan2(-x, -y) * 180 / .pi
        let a = abs(roll)
        switch current {
        case .portrait:
            if a >= 180 - exitAngle { return .upsideDown }
            if roll >= enterAngle { return .landscapeLeft }
            if roll <= -enterAngle { return .landscapeRight }
            return .portrait
        case .landscapeLeft, .landscapeRight:
            if a <= exitAngle { return .portrait }
            if a >= 180 - exitAngle { return .upsideDown }
            return roll > 0 ? .landscapeLeft : .landscapeRight
        case .upsideDown:
            if a <= exitAngle { return .portrait }
            if a <= 180 - enterAngle { return roll > 0 ? .landscapeLeft : .landscapeRight }
            return .upsideDown
        }
    }
}

@MainActor
@Observable
public final class OrientationMonitor {
    public private(set) var tilt: DeviceTilt = .portrait
    private let motion = CMMotionManager()

    public init() {}

    public func start() {
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        motion.accelerometerUpdateInterval = 1.0 / 20.0
        motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let a = data?.acceleration else { return }
            let x = a.x, y = a.y
            MainActor.assumeIsolated {
                guard let self else { return }
                let n = DeviceTilt.next(from: self.tilt, gravityX: x, gravityY: y)
                if n != self.tilt { self.tilt = n }
            }
        }
    }

    public func stop() { motion.stopAccelerometerUpdates() }
}
