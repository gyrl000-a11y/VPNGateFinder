import CoreVideo
import XCTest
@testable import DropFill

/// v3.4: 세로 9:16 채우기, 가장자리 색, 버전 표시, 챌린지 결과 덮어쓰기
final class V34Tests: XCTestCase {
    /// iPhone 18 Pro 세로 화면(pt)
    private let phone = CGSize(width: 402, height: 874)

    // MARK: 배치

    func testLandscapeVideoFills916AndCropsSides() {
        let l = VideoFillMath.layout(container: phone, video: CGSize(width: 1920, height: 1080), fill: true)
        XCTAssertTrue(l.zoomed)
        XCTAssertEqual(l.videoRect.height, 402 * 16 / 9, accuracy: 0.5, "세로 16 틀 높이까지 채움")
        XCTAssertEqual(l.videoRect.midX, phone.width / 2, accuracy: 0.5, "처음엔 가운데")
        XCTAssertEqual(l.videoRect.midY, phone.height / 2, accuracy: 0.5)
        let r = VideoFillMath.visibleRange(l, container: phone)
        XCTAssertEqual(r.upperBound - r.lowerBound, (9.0 / 16) / (16.0 / 9), accuracy: 0.005, "16:9는 가로 약 32%만 보임")
    }

    func testSquareVideoZoom() {
        let l = VideoFillMath.layout(container: phone, video: CGSize(width: 1080, height: 1080), fill: true)
        XCTAssertTrue(l.zoomed)
        let r = VideoFillMath.visibleRange(l, container: phone)
        XCTAssertEqual(r.upperBound - r.lowerBound, 0.5625, accuracy: 0.005)
    }

    func testFillOffKeepsWholeVideo() {
        let l = VideoFillMath.layout(container: phone, video: CGSize(width: 1920, height: 1080), fill: false)
        XCTAssertFalse(l.zoomed)
        XCTAssertEqual(l.videoRect.width, phone.width, accuracy: 0.5)
        XCTAssertEqual(l.videoRect.height, 402 * 9 / 16, accuracy: 0.5)
    }

    func testOnlyPortraitAndOnlyWideVideos() {
        let landscapeScreen = CGSize(width: 874, height: 402)
        XCTAssertFalse(VideoFillMath.layout(container: landscapeScreen, video: CGSize(width: 1920, height: 1080), fill: true).zoomed,
                       "가로 화면에선 전체 보기 그대로")
        XCTAssertFalse(VideoFillMath.layout(container: phone, video: CGSize(width: 1080, height: 1920), fill: true).zoomed,
                       "세로 영상은 손대지 않음")
        XCTAssertTrue(VideoFillMath.layout(container: phone, video: CGSize(width: 1080, height: 1350), fill: true).zoomed,
                      "4:5도 9:16보다 넓으니 채움")
    }

    func testLowResolutionZoomIsCapped() {
        let v = CGSize(width: 1280, height: 720)
        let fit = VideoFillMath.layout(container: phone, video: v, fill: false)
        let l = VideoFillMath.layout(container: phone, video: v, fill: true)
        XCTAssertTrue(l.zoomed)
        XCTAssertEqual(l.videoRect.height / fit.videoRect.height, VideoFillMath.lowResZoomCap, accuracy: 0.01,
                       "720p는 2배까지만 (뭉개짐 방지)")
        XCTAssertGreaterThan(l.videoRect.minY, 1, "모자라는 위아래는 색 채움")
    }

    func testFocusIsClampedToEdges() {
        let v = CGSize(width: 1920, height: 1080)
        let left = VideoFillMath.layout(container: phone, video: v, fill: true, focusX: 0)
        XCTAssertEqual(left.videoRect.minX, 0, accuracy: 0.01, "왼쪽 끝 너머로 빈틈 없음")
        let right = VideoFillMath.layout(container: phone, video: v, fill: true, focusX: 1)
        XCTAssertEqual(right.videoRect.maxX, phone.width, accuracy: 0.01)
        let mid = VideoFillMath.layout(container: phone, video: v, fill: true, focusX: 0.4)
        XCTAssertEqual(mid.videoRect.minX + 0.4 * mid.videoRect.width, phone.width / 2, accuracy: 0.01)
    }

    // MARK: 핀치·사람 맞춤

    func testPinchThresholds() {
        XCTAssertEqual(VideoFillMath.pinchResult(1.3), true)
        XCTAssertEqual(VideoFillMath.pinchResult(0.7), false)
        XCTAssertNil(VideoFillMath.pinchResult(1.02), "살짝 닿은 건 무시")
    }

    @MainActor
    func testPinchPersistsSetting() {
        let s = VideoFillSettings.shared
        let before = s.fill
        defer { s.fill = before }
        s.fill = false
        XCTAssertEqual(s.pinch(1.4), "9:16으로 채움")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: VideoFillSettings.fillKey), "앱을 다시 열어도 유지")
        XCTAssertNil(s.pinch(1.4), "이미 켜져 있으면 그대로")
        XCTAssertEqual(s.pinch(0.6), "전체 보기")
        XCTAssertFalse(UserDefaults.standard.bool(forKey: VideoFillSettings.fillKey))
    }

    func testPersonFocus() {
        let a = CGRect(x: 0.40, y: 0.1, width: 0.1, height: 0.6)
        let b = CGRect(x: 0.55, y: 0.1, width: 0.1, height: 0.6)
        XCTAssertEqual(VideoFillMath.personFocus([a, b], visibleWidth: 0.32) ?? -1, 0.525, accuracy: 0.001, "둘 다 들어가면 가운데")
        let far = CGRect(x: 0.05, y: 0.1, width: 0.08, height: 0.3)
        let big = CGRect(x: 0.70, y: 0.1, width: 0.15, height: 0.8)
        XCTAssertEqual(VideoFillMath.personFocus([far, big], visibleWidth: 0.32) ?? -1, big.midX, accuracy: 0.001, "멀면 큰 사람")
        XCTAssertNil(VideoFillMath.personFocus([], visibleWidth: 0.32))
        XCTAssertFalse(VideoFillMath.shouldRefocus(from: 0.5, to: 0.53), "조금 움직인 건 무시")
        XCTAssertTrue(VideoFillMath.shouldRefocus(from: 0.5, to: 0.6))
    }

    // MARK: 가장자리 색

    func testYCbCrToRGB() {
        XCTAssertEqual(VideoFillMath.rgb(y: 255, cb: 128, cr: 128, fullRange: true).r, 1, accuracy: 0.01)
        XCTAssertEqual(VideoFillMath.rgb(y: 16, cb: 128, cr: 128, fullRange: false).g, 0, accuracy: 0.01)
        let red = VideoFillMath.rgb(y: 63, cb: 102, cr: 240, fullRange: false)
        XCTAssertGreaterThan(red.r, 0.9)
        XCTAssertLessThan(red.g, 0.1)
    }

    func testEdgeColorsBGRA() throws {
        let pb = try makeBuffer(format: kCVPixelFormatType_32BGRA, w: 64, h: 64)
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<64 {
            for x in 0..<64 {
                let p = base + y * bpr + x * 4
                // 위 절반 빨강, 아래 절반 파랑
                p[0] = y < 32 ? 0 : 255; p[1] = 0; p[2] = y < 32 ? 255 : 0; p[3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let c = try XCTUnwrap(VideoFillMath.edgeColors(pb, xRange: 0.3...0.7))
        XCTAssertEqual(c.top.r, 1, accuracy: 0.01)
        XCTAssertEqual(c.top.b, 0, accuracy: 0.01)
        XCTAssertEqual(c.bottom.b, 1, accuracy: 0.01)
        XCTAssertEqual(c.bottom.r, 0, accuracy: 0.01)
    }

    func testEdgeColorsBiPlanar() throws {
        let pb = try makeBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, w: 64, h: 64)
        CVPixelBufferLockBaseAddress(pb, [])
        let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
        memset(yBase, 255, CVPixelBufferGetBytesPerRowOfPlane(pb, 0) * 64)
        memset(cBase, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * 32)
        CVPixelBufferUnlockBaseAddress(pb, [])
        let c = try XCTUnwrap(VideoFillMath.edgeColors(pb, xRange: 0...1))
        XCTAssertEqual(c.top.g, 1, accuracy: 0.02, "흰 화면이면 흰색")
        XCTAssertEqual(c.bottom.b, 1, accuracy: 0.02)
    }

    private func makeBuffer(format: OSType, w: Int, h: Int) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let ok = CVPixelBufferCreate(nil, w, h, format, nil, &pb)
        guard ok == kCVReturnSuccess, let b = pb else { throw XCTSkip("픽셀 버퍼를 만들 수 없어요") }
        return b
    }

    // MARK: 버전 표시

    func testVersionLabel() {
        let info: [String: Any] = ["CFBundleShortVersionString": "3.4", "CFBundleVersion": "25", "DFGitCommit": "abc1234def"]
        XCTAssertEqual(AppVersion.label(info), "DropFill 버전 3.4 · 빌드 25 · 커밋 abc1234")
        let noCommit: [String: Any] = ["CFBundleShortVersionString": "3.4", "CFBundleVersion": "25", "DFGitCommit": ""]
        XCTAssertEqual(AppVersion.label(noCommit), "DropFill 버전 3.4 · 빌드 25", "직접 빌드하면 커밋 없이")
    }

    func testInfoPlistHasCommitKey() {
        XCTAssertNotNil(Bundle.main.infoDictionary?[AppVersion.commitKey], "project.yml의 DFGitCommit 칸이 Info.plist에 있어야 함")
        XCTAssertNotNil(Bundle.main.infoDictionary?["CFBundleVersion"])
    }

    // MARK: 챌린지

    func testCompletedChallengeIsNotOverwritten() {
        XCTAssertTrue(SoloChallengeDirector.acceptsResult(alreadyCompleted: false))
        XCTAssertFalse(SoloChallengeDirector.acceptsResult(alreadyCompleted: true), "완주 뒤 오는 '실패'는 무시")
    }
}
