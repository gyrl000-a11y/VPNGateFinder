import Foundation
import simd

/// 자체 제작 필름 룩 → 33×33×33 3D LUT (RGBA Half-Float)
/// 채널 믹서 + 섀도·하이라이트 분할 토닝 + 채도 + 블랙/화이트 포인트로 만든다.
public enum FilmLUT {
    public static let size = 33

    struct Recipe {
        var mixer: simd_float3x3 = matrix_identity_float3x3
        var shadowTint = SIMD3<Float>(0, 0, 0)
        var highlightTint = SIMD3<Float>(0, 0, 0)
        var saturation: Float = 1
        var blackPoint: Float = 0
        var whitePoint: Float = 1
        var mono: SIMD3<Float>? = nil
    }

    static func recipe(_ look: FilmLook) -> Recipe {
        var r = Recipe()
        switch look {
        case .warm400:
            r.mixer = simd_float3x3(rows: [SIMD3(1.04, -0.02, -0.02), SIMD3(0.02, 0.98, 0.0), SIMD3(-0.02, 0.04, 0.96)])
            r.shadowTint = SIMD3(0.015, 0.008, -0.01)
            r.highlightTint = SIMD3(0.03, 0.012, -0.03)
            r.saturation = 0.93
            r.blackPoint = 0.02
        case .coolNeg200:
            r.mixer = simd_float3x3(rows: [SIMD3(0.97, 0.03, 0.0), SIMD3(0.0, 1.0, 0.0), SIMD3(0.0, 0.03, 1.0)])
            r.shadowTint = SIMD3(-0.02, 0.01, 0.025)
            r.highlightTint = SIMD3(-0.005, 0.005, 0.01)
            r.saturation = 0.85
            r.blackPoint = 0.03
            r.whitePoint = 0.97
        case .vividSlide100:
            r.mixer = simd_float3x3(rows: [SIMD3(1.08, -0.06, -0.02), SIMD3(-0.03, 1.06, -0.03), SIMD3(-0.02, -0.06, 1.1)])
            r.shadowTint = SIMD3(0.0, -0.005, 0.015)
            r.saturation = 1.2
        case .mono400:
            r.mono = SIMD3(0.40, 0.45, 0.15)
            r.shadowTint = SIMD3(0.004, 0.004, 0.006)
            r.highlightTint = SIMD3(0.01, 0.008, 0.002)
            r.saturation = 0
            r.blackPoint = 0.015
        case .tungsten800:
            r.mixer = simd_float3x3(rows: [SIMD3(1.0, 0.0, 0.0), SIMD3(0.0, 1.0, 0.02), SIMD3(0.02, 0.0, 1.02)])
            r.shadowTint = SIMD3(-0.02, 0.012, 0.03)
            r.highlightTint = SIMD3(0.025, 0.005, -0.02)
            r.saturation = 0.95
            r.blackPoint = 0.025
        case .faded160:
            r.mixer = simd_float3x3(rows: [SIMD3(0.98, 0.02, 0.0), SIMD3(0.0, 1.0, 0.0), SIMD3(0.0, 0.02, 0.98)])
            r.shadowTint = SIMD3(0.0, 0.012, 0.008)
            r.highlightTint = SIMD3(0.015, 0.008, -0.005)
            r.saturation = 0.75
            r.blackPoint = 0.08
            r.whitePoint = 0.94
        }
        return r
    }

    /// 표시용 RGB(0~1) 한 점을 룩으로 변환
    public static func apply(_ look: FilmLook, _ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let r = recipe(look)
        var c = r.mixer * rgb
        let luma = simd_dot(c, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        if let m = r.mono {
            let y = simd_dot(rgb, m)
            c = SIMD3(repeating: y)
        } else {
            c = SIMD3(repeating: luma) + (c - SIMD3(repeating: luma)) * r.saturation
        }
        // 어두운 쪽·밝은 쪽에 다른 색을 얹는 분할 토닝
        let shadowW = max(0, 1 - luma * 2)
        let highW = max(0, luma * 2 - 1)
        c += r.shadowTint * shadowW + r.highlightTint * highW
        c = SIMD3(repeating: r.blackPoint) + c * (r.whitePoint - r.blackPoint)
        return simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    /// 텍스처용 데이터 (R 가장 빠르게, 그다음 G, B 순서, RGBA Float16)
    public static func make(_ look: FilmLook) -> [Float16] {
        let n = size
        var out = [Float16](repeating: 0, count: n * n * n * 4)
        let scale = 1 / Float(n - 1)
        var i = 0
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let c = apply(look, SIMD3(Float(r) * scale, Float(g) * scale, Float(b) * scale))
                    out[i] = Float16(c.x); out[i + 1] = Float16(c.y); out[i + 2] = Float16(c.z); out[i + 3] = 1
                    i += 4
                }
            }
        }
        return out
    }
}
