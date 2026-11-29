import CoreVideo
@preconcurrency import Metal
import MetalKit
import SwiftUI

/// 카메라 프레임(CVPixelBuffer)을 CPU 복사 없이 Metal 텍스처로 바로 묶어 120Hz로 그리는 뷰파인더.
/// 같은 필름 룩(커브·LUT·비네팅·그레인)을 가볍게 적용해 찍기 전에 결과를 본다.
struct ProMotionViewfinder: UIViewRepresentable {
    let pipeline: A20FilmPipeline
    let frames: FrameStore
    let preset: FilmPreset
    /// 화면 비율 4:3 채우기
    let aspect: CGFloat = 3.0 / 4.0

    func makeCoordinator() -> Renderer { Renderer(pipeline: pipeline, frames: frames) }

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: pipeline.device)
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 120
        v.isPaused = false
        v.enableSetNeedsDisplay = false
        v.delegate = context.coordinator
        v.backgroundColor = .black
        context.coordinator.preset = preset
        return v
    }

    func updateUIView(_ v: MTKView, context: Context) {
        context.coordinator.preset = preset
    }

    static func dismantleUIView(_ v: MTKView, coordinator: Renderer) {
        v.isPaused = true
        v.delegate = nil
        coordinator.flush()
    }

    @MainActor
    final class Renderer: NSObject, MTKViewDelegate {
        let pipeline: A20FilmPipeline
        let frames: FrameStore
        var preset = FilmPreset.builtIns[0]
        private var cache: CVMetalTextureCache?
        private var seen = 0
        private var current: CVMetalTexture?
        private let start = CACurrentMediaTime()

        init(pipeline: A20FilmPipeline, frames: FrameStore) {
            self.pipeline = pipeline
            self.frames = frames
            super.init()
            CVMetalTextureCacheCreate(nil, nil, pipeline.device, nil, &cache)
        }

        func flush() {
            current = nil
            if let c = cache { CVMetalTextureCacheFlush(c, 0) }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            // 새 프레임이 왔을 때만 텍스처를 다시 묶음 (복사 없음)
            if let pb = frames.take(after: &seen), let cache {
                var tex: CVMetalTexture?
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm,
                                                          CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), 0, &tex)
                if let tex { current = tex }
            }
            guard let cv = current, let camTex = CVMetalTextureGetTexture(cv),
                  let lut = pipeline.lut(preset.look),
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let cb = pipeline.queue.makeCommandBuffer(),
                  let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }

            // 센서(가로) → 세로 화면, 4:3을 화면에 꽉 채우기
            let viewW = Float(view.drawableSize.width), viewH = Float(view.drawableSize.height)
            let camAspect = Float(camTex.height) / Float(camTex.width)   // 회전 뒤 가로/세로
            let viewAspect = viewW / max(viewH, 1)
            var scale = SIMD2<Float>(1, 1)
            if viewAspect > camAspect { scale.y = viewAspect / camAspect } else { scale.x = camAspect / viewAspect }
            var params = PreviewParams(scale: scale, rotate: 1, time: Float(CACurrentMediaTime() - start).truncatingRemainder(dividingBy: 97))
            var u = FilmUniforms(preset, width: Int(viewW), height: Int(viewH), seed: 0)

            enc.setRenderPipelineState(pipeline.previewPipeline)
            enc.setFragmentTexture(camTex, index: 0)
            enc.setFragmentTexture(lut, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<FilmUniforms>.stride, index: 0)
            enc.setFragmentBytes(&params, length: MemoryLayout<PreviewParams>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cb.present(drawable)
            cb.commit()
        }
    }
}

/// 셰이더의 PreviewParams와 같은 배치 (float2 + float + float = 16바이트)
struct PreviewParams {
    var scale: SIMD2<Float>
    var rotate: Float
    var time: Float
}
