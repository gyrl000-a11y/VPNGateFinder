import AVFoundation
import CoreVideo
import SwiftData
import XCTest
@testable import DropFill

/// v3.3: 영상 첫 재생 멈춤(재생 의도 ↔ 실제 상태 동기화)
final class V33Tests: XCTestCase {

    // MARK: 화면 상태 계산

    func testDisplayFollowsRealStatus() {
        // 멈춰 있으면 의도와 상관없이 재생 버튼 (예전 버그: 의도만 true라 일시정지 버튼이 떴음)
        XCTAssertEqual(PlaybackSync.display(wantsPlay: true, status: .paused), .paused)
        XCTAssertEqual(PlaybackSync.display(wantsPlay: false, status: .paused), .paused)
        XCTAssertEqual(PlaybackSync.display(wantsPlay: true, status: .playing), .playing)
        // 준비 중: 재생을 원할 때만 불러오는 중 표시
        XCTAssertEqual(PlaybackSync.display(wantsPlay: true, status: .waitingToPlayAtSpecifiedRate), .loading)
        XCTAssertEqual(PlaybackSync.display(wantsPlay: false, status: .waitingToPlayAtSpecifiedRate), .paused)
    }

    func testToggleUsesWhatIsShown() {
        XCTAssertTrue(PlaybackSync.toggledIntent(.paused), "재생 버튼이 보이면 누르면 재생")
        XCTAssertFalse(PlaybackSync.toggledIntent(.playing))
        XCTAssertFalse(PlaybackSync.toggledIntent(.loading), "준비 중에 누르면 멈춤")
    }

    func testKickOnlyWhenReadyAndNotPlaying() {
        XCTAssertTrue(PlaybackSync.needsKick(wantsPlay: true, itemReady: true, status: .paused))
        XCTAssertTrue(PlaybackSync.needsKick(wantsPlay: true, itemReady: true, status: .waitingToPlayAtSpecifiedRate))
        XCTAssertFalse(PlaybackSync.needsKick(wantsPlay: true, itemReady: true, status: .playing))
        XCTAssertFalse(PlaybackSync.needsKick(wantsPlay: true, itemReady: false, status: .paused), "준비 전엔 기다림")
        XCTAssertFalse(PlaybackSync.needsKick(wantsPlay: false, itemReady: true, status: .paused), "사용자가 멈춘 건 다시 안 틂")
    }

    func testExternalStopDropsIntent() {
        // 돌던 영상이 파일 끝·시스템 중단으로 멈춤 → 의도도 내림
        XCTAssertTrue(PlaybackSync.externallyStopped(wasPlaying: true, wantsPlay: true, status: .paused))
        // 처음 열 때(아직 재생 전)의 멈춤은 준비 대기라 의도 유지
        XCTAssertFalse(PlaybackSync.externallyStopped(wasPlaying: false, wantsPlay: true, status: .paused))
        XCTAssertFalse(PlaybackSync.externallyStopped(wasPlaying: true, wantsPlay: true, status: .waitingToPlayAtSpecifiedRate))
    }

    // MARK: 실제 AVPlayer

    /// 영상을 처음 열면 일시정지→재생을 다시 누르지 않아도 실제로 재생이 시작되고, 버튼도 그 상태를 따른다
    @MainActor
    func testPlayerActuallyStartsOnOpen() async throws {
        let url = try await Self.makeTestVideo(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let schema = Schema(PrivateStore.models)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let clip = PlayableClip(id: UUID(), mediaID: UUID(), fileURL: url, title: "테스트", start: 0.5, end: 2.5,
                                rating: 3, lastPlayedAt: nil, isAuto: true)
        let m = ABPlayerModel(mode: .reel([clip]), context: container.mainContext)
        defer { m.stop() }

        var playing = false
        for _ in 0..<100 {
            if m.display == .playing { playing = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(playing, "처음 열었을 때 실제로 재생돼야 함 (display=\(m.display), status=\(m.player.timeControlStatus.rawValue))")
        XCTAssertEqual(m.player.timeControlStatus, .playing)

        // 멈추면 버튼도 바로 재생 버튼
        m.pause()
        XCTAssertFalse(m.wantsPlay)
        for _ in 0..<20 where m.display != .paused { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(m.display, .paused)
        XCTAssertFalse(m.isPlaying)
        // 다시 누르면 재생
        m.toggle()
        var resumed = false
        for _ in 0..<50 {
            if m.display == .playing { resumed = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(resumed)
    }

    /// 64×64 단색 H.264 영상을 임시 폴더에 만듦
    static func makeTestVideo(seconds: Int, fps: Int32 = 10) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("v33-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw XCTSkip("영상 인코더를 쓸 수 없어요: \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<(seconds * Int(fps)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var pb: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buf = pb else {
                throw XCTSkip("픽셀 버퍼를 만들 수 없어요")
            }
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddress(buf) {
                memset(base, Int32(i * 3 % 255), CVPixelBufferGetDataSize(buf))
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw XCTSkip("영상 만들기 실패: \(String(describing: writer.error))") }
        return url
    }
}
