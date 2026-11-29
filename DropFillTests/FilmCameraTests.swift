import CoreImage
import FilmCameraKit
import Metal
import XCTest

/// 필름 카메라 모듈 검증 (시뮬레이터에는 카메라가 없어서 계산·셰이더·저장 경로를 검사)
final class FilmCameraTests: XCTestCase {
    // MARK: 룩·프리셋

    func testLUTLooksStayInRangeAndMonoIsGray() {
        for look in FilmLook.allCases {
            for v: Float in [0, 0.18, 0.5, 1] {
                let c = FilmLUT.apply(look, SIMD3(v, v * 0.8, v * 0.6))
                XCTAssertTrue((0...1).contains(c.x) && (0...1).contains(c.y) && (0...1).contains(c.z), "\(look) \(v)")
            }
        }
        let g = FilmLUT.apply(.mono400, SIMD3(0.9, 0.2, 0.1))
        XCTAssertEqual(g.x, g.z, accuracy: 0.02, "흑백은 R·G·B가 거의 같아야 함")
        // 바랜 160은 검정이 떠 있음
        XCTAssertGreaterThan(FilmLUT.apply(.faded160, SIMD3(0, 0, 0)).y, 0.05)
        XCTAssertEqual(FilmLUT.make(.warm400).count, 33 * 33 * 33 * 4)
    }

    func testPresetsCodableAndUniformLayout() throws {
        let data = try JSONEncoder().encode(FilmPreset.builtIns)
        let back = try JSONDecoder().decode([FilmPreset].self, from: data)
        XCTAssertEqual(back, FilmPreset.builtIns)
        XCTAssertEqual(Set(FilmPreset.builtIns.map(\.id)).count, FilmPreset.builtIns.count)
        // 셰이더의 FilmUniforms(float 16개)와 크기가 같아야 함
        XCTAssertEqual(MemoryLayout<FilmUniforms>.stride, 64)
        XCTAssertEqual(ApertureStop.allCases.compactMap(\.fNumber), [1.48, 1.8, 2.8, 4.0])
        XCTAssertTrue(FocalLength.mm48.supportsAperture)
        XCTAssertFalse(FocalLength.mm13.supportsAperture)
        XCTAssertFalse(FocalLength.mm100.supportsAperture)
        XCTAssertEqual(FocalLength.mm35.wideZoom, 35.0 / 24.0, accuracy: 0.001)
    }

    func testFileStorageRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("film-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = FileFilmStorage(directory: dir)
        let empty = try await s.loadCustomPresets()
        XCTAssertTrue(empty.isEmpty)
        let p = FilmPreset(name: "내 필름", look: .tungsten800, virtualISO: 1600)
        try await s.saveCustomPresets([p])
        let loaded = try await s.loadCustomPresets()
        XCTAssertEqual(loaded, [p])
    }

    // MARK: 기울기 (히스테리시스 58° / 35°)

    private func tilt(_ deg: Double, from: DeviceTilt) -> DeviceTilt {
        let r = deg * .pi / 180
        return DeviceTilt.next(from: from, gravityX: -sin(r), gravityY: -cos(r))
    }

    func testOrientationHysteresis() {
        XCTAssertEqual(tilt(0, from: .portrait), .portrait)
        XCTAssertEqual(tilt(50, from: .portrait), .portrait, "58° 전에는 그대로")
        XCTAssertEqual(tilt(62, from: .portrait), .landscapeLeft)
        XCTAssertEqual(tilt(-62, from: .portrait), .landscapeRight)
        XCTAssertEqual(tilt(45, from: .landscapeLeft), .landscapeLeft, "35°까지 돌아와야 세로")
        XCTAssertEqual(tilt(30, from: .landscapeLeft), .portrait)
        XCTAssertEqual(tilt(178, from: .portrait), .upsideDown)
        XCTAssertEqual(DeviceTilt.next(from: .landscapeLeft, gravityX: 0, gravityY: 0.05), .landscapeLeft, "평평하면 유지")
        XCTAssertEqual(DeviceTilt.landscapeLeft.iconAngle, 90)
    }

    // MARK: 하드웨어 가드

    func testHardwareGuardHidesOnSimulator() {
        // 시뮬레이터에는 가변 조리개 카메라가 없으므로 카메라 기능이 꺼져야 함
        XCTAssertFalse(HardwareCapabilityGuard.isSupported)
    }

    // MARK: Metal 셰이더 실제 실행

    private func texture(_ d: MTLDevice, _ w: Int, _ h: Int, fill: (Int, Int) -> SIMD4<Float>) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        desc.storageMode = .shared
        let t = d.makeTexture(descriptor: desc)!
        var px = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let v = fill(x, y)
            let i = (y * w + x) * 4
            px[i] = Float16(v.x); px[i + 1] = Float16(v.y); px[i + 2] = Float16(v.z); px[i + 3] = Float16(v.w)
        } }
        px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 8) }
        return t
    }

    private func read(_ t: MTLTexture) -> [Float] {
        var px = [Float16](repeating: 0, count: t.width * t.height * 4)
        px.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: t.width * 8, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0) }
        return px.map(Float.init)
    }

    func testFusedDevelopRunsOnGPU() async throws {
        let p = try A20FilmPipeline()
        let w = 96, h = 72
        // 가운데 아주 밝은 점(하이라이트) + 나머지는 18% 회색
        let src = texture(p.device, w, h) { x, y in
            abs(x - w / 2) < 3 && abs(y - h / 2) < 3 ? SIMD4(6, 6, 6, 1) : SIMD4(0.18, 0.18, 0.18, 1)
        }
        let out = texture(p.device, w, h) { _, _ in .zero }
        var preset = FilmPreset.builtIns[0]
        preset.grainAmount = 0
        let cb = p.device.makeCommandQueue()!.makeCommandBuffer()!
        try p.encodeDevelop(cb, source: src, output: out, preset: preset, seed: 1)
        cb.commit()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            cb.addCompletedHandler { _ in c.resume() }
        }
        XCTAssertNil(cb.error)
        let v = read(out)
        func px(_ x: Int, _ y: Int) -> Float { v[(y * w + x) * 4 + 1] }
        XCTAssertTrue(v.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }, "결과는 0~1")
        XCTAssertGreaterThan(px(w / 2, h / 2), px(10, h / 2), "하이라이트는 밝게")
        XCTAssertGreaterThan(px(w / 2 + 8, h / 2), px(w / 2 + 30, h / 2), "할레이션이 하이라이트 주변으로 번짐")
        XCTAssertGreaterThan(px(20, h / 2), px(1, 1), "비네팅: 모서리가 더 어두움")
    }

    func testTextureToImageKeepsTopUp() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw XCTSkip("Metal 없음") }
        let ctx = CIContext(mtlCommandQueue: q)
        let w = 16, h = 16
        // Core Image 좌표: 위쪽(큰 y) 절반이 빨강
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: h / 2, width: w, height: h / 2))
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: w, height: h / 2))
        let img = red.composited(over: blue)
        let tex = texture(d, w, h) { _, _ in .zero }
        let cs = CGColorSpace(name: CGColorSpace.displayP3)!
        let cb = q.makeCommandBuffer()!
        ctx.render(img, to: tex, commandBuffer: cb, bounds: img.extent, colorSpace: cs)
        cb.commit()
        cb.waitUntilCompleted()
        // 현상 파이프라인과 같은 방법으로 다시 이미지로
        let back = try XCTUnwrap(A20FilmPipeline.image(from: tex, colorSpace: cs))
        var row = [UInt8](repeating: 0, count: w * 4)
        // 비트맵 0행 = 맨 위
        ctx.render(back, toBitmap: &row, rowBytes: w * 4, bounds: CGRect(x: 0, y: h - 1, width: w, height: 1),
                   format: .RGBA8, colorSpace: cs)
        XCTAssertGreaterThan(row[0], 200, "맨 위가 빨강이어야 함 (사진이 뒤집히지 않음): \(row[0...3])")
        XCTAssertLessThan(row[2], 60)
    }
}
