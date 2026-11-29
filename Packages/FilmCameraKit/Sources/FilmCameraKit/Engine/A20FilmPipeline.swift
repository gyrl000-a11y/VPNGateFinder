@preconcurrency import CoreImage
import Foundation
@preconcurrency import Metal
import os

/// A20 Pro GPU 현상 파이프라인.
/// 카메라를 열 때 MTLHeap(48MP 반정밀도 2장 + 1/4 해상도 2장)을 한 번 만들고, 촬영마다 그 안에서 텍스처를 재사용한다.
/// 닫으면 `release()`로 힙을 바로 돌려줘서 앱 상주 메모리가 늘지 않게 한다.
public final class A20FilmPipeline: @unchecked Sendable {
    public enum PipelineError: LocalizedError {
        case noDevice, compile(String), heap, decode, encode
        public var errorDescription: String? {
            switch self {
            case .noDevice: return "Metal 장치를 찾지 못했어요"
            case .compile(let m): return "셰이더 컴파일 실패: \(m)"
            case .heap: return "현상용 메모리를 확보하지 못했어요"
            case .decode: return "RAW를 읽지 못했어요"
            case .encode: return "HEIF로 저장하지 못했어요"
            }
        }
    }

    /// 48MP(8064×6048) 기준
    public static let maxWidth = 8064
    public static let maxHeight = 6048

    public let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    let downsample: MTLComputePipelineState
    let blur: MTLComputePipelineState
    let develop: MTLComputePipelineState
    let doubleExposure: MTLComputePipelineState
    let swirl: MTLComputePipelineState
    public let previewPipeline: MTLRenderPipelineState
    let ciContext: CIContext
    private var heap: MTLHeap?
    private let lock = OSAllocatedUnfairLock()
    private var luts: [FilmLook: MTLTexture] = [:]

    /// 프로세스 동안 컴파일 결과 재사용
    nonisolated(unsafe) private static var cachedLibrary: MTLLibrary?
    private static let libraryLock = OSAllocatedUnfairLock()

    public init(pixelFormat: MTLPixelFormat = .bgra8Unorm) throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw PipelineError.noDevice }
        device = d
        queue = q
        let lib: MTLLibrary = try Self.libraryLock.withLockUnchecked {
            if let l = Self.cachedLibrary { return l }
            do {
                let opts = MTLCompileOptions()
                opts.mathMode = .fast
                let l = try d.makeLibrary(source: FilmShaders.source, options: opts)
                Self.cachedLibrary = l
                return l
            } catch {
                throw PipelineError.compile(error.localizedDescription)
            }
        }
        library = lib
        // init 안에서 self를 잡지 않도록 지역 값만 씀
        func kernel(_ name: String) throws -> MTLComputePipelineState {
            guard let f = lib.makeFunction(name: name) else { throw PipelineError.compile(name) }
            return try d.makeComputePipelineState(function: f)
        }
        downsample = try kernel("halation_downsample")
        blur = try kernel("blur_pass")
        develop = try kernel("fused_develop")
        doubleExposure = try kernel("double_exposure")
        swirl = try kernel("swirly_bokeh")
        let rp = MTLRenderPipelineDescriptor()
        rp.vertexFunction = lib.makeFunction(name: "preview_vertex")
        rp.fragmentFunction = lib.makeFunction(name: "preview_fragment")
        rp.colorAttachments[0].pixelFormat = pixelFormat
        previewPipeline = try d.makeRenderPipelineState(descriptor: rp)
        ciContext = CIContext(mtlCommandQueue: q, options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    }

    // MARK: 메모리 풀

    static func descriptor(_ w: Int, _ h: Int) -> MTLTextureDescriptor {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        return d
    }

    /// 카메라 진입 시 1회: 48MP 2장 + 1/4 해상도 2장이 들어갈 힙
    public func prepareHeap() throws {
        try lock.withLockUnchecked {
            if heap != nil { return }
            let full = device.heapTextureSizeAndAlign(descriptor: Self.descriptor(Self.maxWidth, Self.maxHeight))
            let quarter = device.heapTextureSizeAndAlign(descriptor: Self.descriptor(Self.maxWidth / 4, Self.maxHeight / 4))
            func aligned(_ s: MTLSizeAndAlign) -> Int { (s.size + s.align - 1) / s.align * s.align }
            let hd = MTLHeapDescriptor()
            hd.size = aligned(full) * 2 + aligned(quarter) * 2
            hd.storageMode = .private
            hd.hazardTrackingMode = .tracked
            guard let h = device.makeHeap(descriptor: hd) else { throw PipelineError.heap }
            h.label = "FilmCameraKit.heap"
            heap = h
        }
    }

    /// 카메라를 닫을 때: 힙·LUT 해제
    public func release() {
        lock.withLockUnchecked {
            heap = nil
            luts.removeAll()
        }
    }

    public var heapSize: Int { lock.withLockUnchecked { heap?.size ?? 0 } }

    func makeTexture(_ w: Int, _ h: Int) throws -> MTLTexture {
        let d = Self.descriptor(w, h)
        let t: MTLTexture? = lock.withLockUnchecked { heap?.makeTexture(descriptor: d) } ?? device.makeTexture(descriptor: d)
        guard let t else { throw PipelineError.heap }
        return t
    }

    // MARK: LUT

    public func lut(_ look: FilmLook) -> MTLTexture? {
        lock.withLockUnchecked {
            if let t = luts[look] { return t }
            let n = FilmLUT.size
            let d = MTLTextureDescriptor()
            d.textureType = .type3D
            d.pixelFormat = .rgba16Float
            d.width = n; d.height = n; d.depth = n
            d.usage = .shaderRead
            d.storageMode = .shared
            guard let t = device.makeTexture(descriptor: d) else { return nil }
            let data = FilmLUT.make(look)
            data.withUnsafeBytes { raw in
                t.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                          withBytes: raw.baseAddress!, bytesPerRow: n * 8, bytesPerImage: n * n * 8)
            }
            luts[look] = t
            return t
        }
    }

    // MARK: 실행

    func dispatch(_ enc: MTLComputeCommandEncoder, _ p: MTLComputePipelineState, _ w: Int, _ h: Int) {
        let tw = p.threadExecutionWidth
        let th = max(1, p.maxTotalThreadsPerThreadgroup / tw)
        enc.setComputePipelineState(p)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    /// 선형 텍스처 → 현상된 텍스처 (단위 테스트에서도 직접 부름)
    public func encodeDevelop(_ cb: MTLCommandBuffer, source: MTLTexture, output: MTLTexture,
                              preset: FilmPreset, seed: Float, swirl swirlAmount: Float = 0) throws {
        let w = source.width, h = source.height
        var u = FilmUniforms(preset, width: w, height: h, seed: seed)
        guard let lut = lut(preset.look) else { throw PipelineError.heap }
        let qa = try makeTexture(max(1, w / 4), max(1, h / 4))
        let qb = try makeTexture(max(1, w / 4), max(1, h / 4))
        guard let enc = cb.makeComputeCommandEncoder() else { throw PipelineError.heap }
        enc.label = "film develop"
        // ① 1/4 하이라이트 추출 ② 가우시안 (가로·세로 두 번씩, 두 번째는 더 넓게)
        enc.setTexture(source, index: 0); enc.setTexture(qa, index: 1)
        enc.setBytes(&u, length: MemoryLayout<FilmUniforms>.stride, index: 0)
        dispatch(enc, downsample, qa.width, qa.height)
        for (from, to, dir) in [(qa, qb, SIMD2<Float>(1, 0)), (qb, qa, SIMD2<Float>(0, 1)),
                                (qa, qb, SIMD2<Float>(2.5, 0)), (qb, qa, SIMD2<Float>(0, 2.5))] {
            var d = dir
            enc.setTexture(from, index: 0); enc.setTexture(to, index: 1)
            enc.setBytes(&d, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            dispatch(enc, blur, to.width, to.height)
        }
        // ③ 단일 패스 현상
        enc.setTexture(source, index: 0); enc.setTexture(qa, index: 1); enc.setTexture(lut, index: 2)
        enc.setTexture(output, index: 3)
        enc.setBytes(&u, length: MemoryLayout<FilmUniforms>.stride, index: 0)
        dispatch(enc, develop, w, h)
        if swirlAmount > 0 {
            // 회오리 보케: 결과를 원본 자리(이제 안 씀)에 그린 뒤 되돌려 복사
            var a = swirlAmount
            enc.setTexture(output, index: 0); enc.setTexture(source, index: 1)
            enc.setBytes(&a, length: MemoryLayout<Float>.stride, index: 0)
            dispatch(enc, swirl, w, h)
        }
        enc.endEncoding()
        if swirlAmount > 0, let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: source, to: output)
            blit.endEncoding()
        }
    }

    /// 다중 노출: 이전 컷(first)과 이번 컷(output)을 섞어 output에 씀
    public func encodeDoubleExposure(_ cb: MTLCommandBuffer, first: MTLTexture, output: MTLTexture,
                                     scratch: MTLTexture, mode: Int) {
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        var m = Int32(mode)
        enc.setTexture(output, index: 0); enc.setTexture(first, index: 1); enc.setTexture(scratch, index: 2)
        enc.setBytes(&m, length: MemoryLayout<Int32>.stride, index: 0)
        dispatch(enc, doubleExposure, output.width, output.height)
        enc.endEncoding()
        if let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: scratch, to: output)
            blit.endEncoding()
        }
    }

    static func commit(_ cb: MTLCommandBuffer) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            cb.addCompletedHandler { b in
                if let e = b.error { c.resume(throwing: e) } else { c.resume() }
            }
            cb.commit()
        }
    }

    // MARK: ProRAW → 현상 → 10-bit HEIF

    public struct DevelopOptions: Sendable {
        public var preset: FilmPreset
        public var swirl: Float = 0
        public var doubleExposureMode: Int? = nil
        public init(preset: FilmPreset) { self.preset = preset }
    }

    /// 다중 노출 첫 컷 (현상 결과를 힙 밖에 보관)
    private var firstExposure: MTLTexture?
    public var hasFirstExposure: Bool { lock.withLockUnchecked { firstExposure != nil } }
    public func clearFirstExposure() { lock.withLockUnchecked { firstExposure = nil } }

    public func develop(dng: Data, options o: DevelopOptions) async throws -> Data {
        guard let raw = CIRAWFilter(imageData: dng, identifierHint: "com.adobe.raw-image") else { throw PipelineError.decode }
        raw.sharpnessAmount = 0
        raw.luminanceNoiseReductionAmount = 0.05
        raw.localToneMapAmount = o.preset.dynamicRange.localToneMap
        raw.boostAmount = 0          // 장면 그대로의 선형 값 (하이라이트 1 초과 유지)
        guard var img = raw.outputImage else { throw PipelineError.decode }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        let w = Int(img.extent.width), h = Int(img.extent.height)
        guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
              let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { throw PipelineError.encode }

        let src = try makeTexture(w, h)
        let out = try makeTexture(w, h)
        guard let cb = queue.makeCommandBuffer() else { throw PipelineError.heap }
        cb.label = "film shot"
        ciContext.render(img, to: src, commandBuffer: cb, bounds: img.extent, colorSpace: linear)
        try encodeDevelop(cb, source: src, output: out, preset: o.preset, seed: Float.random(in: 0..<1000), swirl: o.swirl)

        var keepFirst = false
        if let mode = o.doubleExposureMode {
            if let first = lock.withLockUnchecked({ firstExposure }), first.width == w, first.height == h {
                encodeDoubleExposure(cb, first: first, output: out, scratch: src, mode: mode)
                lock.withLockUnchecked { firstExposure = nil }
            } else {
                keepFirst = true
            }
        }
        try await Self.commit(cb)

        if keepFirst {
            // 첫 컷은 저장하지 않고 다음 컷과 섞을 때까지 보관
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .private
            guard let keep = device.makeTexture(descriptor: d), let cb2 = queue.makeCommandBuffer(),
                  let blit = cb2.makeBlitCommandEncoder() else { throw PipelineError.heap }
            blit.copy(from: out, to: keep)
            blit.endEncoding()
            try await Self.commit(cb2)
            lock.withLockUnchecked { firstExposure = keep }
            return Data()
        }

        var props = img.properties
        props[kCGImagePropertyOrientation as String] = 1
        guard let result = Self.image(from: out, colorSpace: p3, properties: props) else { throw PipelineError.encode }
        return try ciContext.heif10Representation(of: result, colorSpace: p3, options: [:])
    }

    /// 이미 있는 사진(예: 로컬 이미지 생성 결과)에 같은 필름 현상을 입힘 → 10-bit HEIF
    public func develop(image cg: CGImage, preset: FilmPreset) async throws -> Data {
        try prepareHeap()
        let img = CIImage(cgImage: cg)
        let w = cg.width, h = cg.height
        guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
              let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { throw PipelineError.encode }
        let src = try makeTexture(w, h)
        let out = try makeTexture(w, h)
        guard let cb = queue.makeCommandBuffer() else { throw PipelineError.heap }
        cb.label = "film develop image"
        ciContext.render(img, to: src, commandBuffer: cb, bounds: img.extent, colorSpace: linear)
        try encodeDevelop(cb, source: src, output: out, preset: preset, seed: Float.random(in: 0..<1000), swirl: 0)
        try await Self.commit(cb)
        guard let result = Self.image(from: out, colorSpace: p3) else { throw PipelineError.encode }
        return try ciContext.heif10Representation(of: result, colorSpace: p3, options: [:])
    }

    /// Core Image로 그린 텍스처 → 다시 Core Image. 위아래가 뒤집히는지는 SDK마다 달라서
    /// 처음 한 번 16×16 시험 이미지로 왕복해 보고 정한다. 단위 테스트가 위아래 방향을 검사한다
    public static func image(from texture: MTLTexture, colorSpace: CGColorSpace, properties: [String: Any] = [:]) -> CIImage? {
        let img = CIImage(mtlTexture: texture, options: [.colorSpace: colorSpace, .properties: properties])
        return roundTripFlips ? img?.oriented(.downMirrored) : img
    }

    /// true면 CIContext.render(to: 텍스처) → CIImage(mtlTexture:) 왕복에서 위아래가 뒤집힘
    static let roundTripFlips: Bool = {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return false }
        let ctx = CIContext(mtlCommandQueue: q)
        let n = 16
        // Core Image 좌표에서 위쪽(큰 y) 절반만 흰색
        let top = CIImage(color: .white).cropped(to: CGRect(x: 0, y: n / 2, width: n, height: n / 2))
        let img = top.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: n, height: n)))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let tex = d.makeTexture(descriptor: desc), let cb = q.makeCommandBuffer(),
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        ctx.render(img, to: tex, commandBuffer: cb, bounds: img.extent, colorSpace: cs)
        cb.commit()
        cb.waitUntilCompleted()
        guard let back = CIImage(mtlTexture: tex, options: [.colorSpace: cs]) else { return false }
        var px = [UInt8](repeating: 0, count: 4)
        // 맨 위 한 줄을 읽어서 흰색이면 그대로, 검정이면 뒤집힘
        ctx.render(back, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: n - 1, width: 1, height: 1),
                   format: .RGBA8, colorSpace: cs)
        return px[0] < 128
    }()
}
