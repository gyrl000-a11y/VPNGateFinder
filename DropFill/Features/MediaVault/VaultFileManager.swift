import AVFoundation
import CoreImage
import Foundation
import Observation
import UIKit

/// 보관함 폴더: 앱 샌드박스 Application Support/Vault (사진첩 권한 안 씀, iCloud 백업 제외, 잠금 중 읽기 불가)
enum VaultFiles {
    static let root: URL = PrivateStore.directory.deletingLastPathComponent().appendingPathComponent("Vault", isDirectory: true)
    static let media = root.appendingPathComponent("Media", isDirectory: true)
    static let thumbs = root.appendingPathComponent("Thumbs", isDirectory: true)

    static func prepare() {
        let fm = FileManager.default
        for d in [root, media, thumbs] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        }
        excludeFromBackup(root)
    }

    static func excludeFromBackup(_ url: URL) {
        var u = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
    }

    static func protect(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        excludeFromBackup(url)
    }

    static func delete(_ item: VaultMediaItem) {
        try? FileManager.default.removeItem(at: item.fileURL)
        if let t = item.thumbnailURL { try? FileManager.default.removeItem(at: t) }
    }

    /// 길이와 썸네일을 만들어 item에 채움. HLS·.movpkg도 썸네일이 꼭 생기게 3단계로 시도:
    /// ① 폴더째 저장된 HLS(.m3u8 + 조각)면 2~3번째 조각에서 ② AVAssetImageGenerator(10% 지점)
    /// ③ 무음 AVPlayer + AVPlayerItemVideoOutput으로 3~5초 지점 한 장 캡처
    /// SwiftData 모델(item)은 메인 액터에서만 만지고, 추출·JPEG 저장은 다른 스레드에서
    @MainActor
    @discardableResult
    static func finalize(_ item: VaultMediaItem) async -> Bool {
        let id = item.id, url = item.fileURL
        let r = await thumbnail(for: url)
        let name = id.uuidString + ".jpg"
        let out = thumbs.appendingPathComponent(name)
        let saved: Bool
        if let cg = r.image {
            saved = await Task.detached(priority: .utility) {
                guard let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.7),
                      (try? data.write(to: out, options: [.atomic, .completeFileProtection])) != nil else { return false }
                excludeFromBackup(out)
                return true
            }.value
        } else {
            saved = false
        }
        if r.duration > 0 || item.durationSec <= 0 { item.durationSec = r.duration }
        if saved {
            item.thumbnailFileName = name
            ThumbCache.shared.removeObject(forKey: id.uuidString as NSString)
        }
        return saved
    }

    /// 썸네일 한 장과 길이
    static func thumbnail(for url: URL) async -> (image: CGImage?, duration: Double) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return (nil, 0) }
        let package = url.pathExtension.lowercased() == "movpkg"
        // ① 폴더째 저장된 HLS
        if isDir.boolValue && !package, let r = await HLSFolderThumb.make(folder: url) { return r }
        // ② 이미지 생성기
        let asset = AVURLAsset(url: url)
        let dur = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let duration = dur.isFinite ? dur : 0
        if !package {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            // 정확한 프레임을 고집하면 키프레임이 먼 영상에서 실패해 썸네일이 안 생김 → 근처 프레임 허용
            gen.requestedTimeToleranceBefore = CMTime(seconds: 3, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 3, preferredTimescale: 600)
            let at = CMTime(seconds: max(min(1, duration), duration * 0.1), preferredTimescale: 600)
            if let cg = try? await gen.image(at: at).image { return (cg, duration) }
        }
        // ③ 플레이어로 한 장 캡처 (.movpkg는 바로 여기)
        let grabbed = await PlayerFrameGrabber.grab(url: url, at: 4)
        return (grabbed.image, duration > 0 ? duration : grabbed.duration)
    }

    /// 파일 앱에서 고른 영상을 보관함으로 복사
    static func importFile(_ src: URL) throws -> String {
        prepare()
        let ext = src.pathExtension.isEmpty ? "mp4" : src.pathExtension.lowercased()
        let name = UUID().uuidString + "." + ext
        let dst = media.appendingPathComponent(name)
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: src, to: dst)
        protect(dst)
        return name
    }
}


/// ① 폴더째 저장된 HLS: 재생목록의 2~3번째 조각을 MP4로 만들어 한 장 뽑음
enum HLSFolderThumb {
    static func make(folder: URL) async -> (image: CGImage?, duration: Double)? {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: folder, includingPropertiesForKeys: nil) else { return nil }
        let lists = en.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "m3u8" }
            .sorted { $0.path.count < $1.path.count }
        for listURL in lists {
            guard var pl = playlist(listURL) else { continue }
            // 마스터 재생목록이면 기기 안에 있는 첫 화질로
            if pl.isMaster {
                guard let v = pl.sortedVariants.first(where: { $0.url.isFileURL && fm.fileExists(atPath: $0.url.path) }),
                      let sub = playlist(v.url) else { continue }
                pl = sub
            }
            let segs = pl.segments.filter { $0.url.isFileURL && $0.key == nil && fm.fileExists(atPath: $0.url.path) }
            for i in [1, 2, 0] where segs.indices.contains(i) {
                if let cg = await frame(segment: segs[i].url, initSegment: pl.initSegment) {
                    return (cg, pl.totalDuration)
                }
            }
        }
        return nil
    }

    private static func playlist(_ url: URL) -> HLSPlaylist? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return HLSPlaylist.parse(text, base: url)
    }

    /// TS 조각은 MP4로 다시 담고, fMP4 조각은 초기화 조각을 앞에 붙여 한 파일로
    private static func frame(segment: URL, initSegment: URL?) async -> CGImage? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("thumb-" + UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let ok: Bool = await Task.detached(priority: .utility) {
            if segment.pathExtension.lowercased() == "ts" {
                return (try? TSRemuxer.remux(input: segment, output: tmp)) != nil
            }
            var data = Data()
            if let i = initSegment, i.isFileURL, let d = try? Data(contentsOf: i) { data.append(d) }
            guard let d = try? Data(contentsOf: segment) else { return false }
            data.append(d)
            return (try? data.write(to: tmp)) != nil
        }.value
        guard ok else { return nil }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: tmp))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        gen.requestedTimeToleranceBefore = .positiveInfinity
        gen.requestedTimeToleranceAfter = .positiveInfinity
        return try? await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
    }
}

/// ③ 무음 AVPlayer + AVPlayerItemVideoOutput으로 한 장 캡처 (화면·소리·잠금 화면 정보 없음)
@MainActor
enum PlayerFrameGrabber {
    static func grab(url: URL, at seconds: Double) async -> (image: CGImage?, duration: Double) {
        // 섞이는 세션: 다른 앱 음악을 끊지 않고 '지금 재생 중'에도 안 뜸.
        // 대기열 유지·트레이너 소리가 돌고 있으면 이미 섞이는 세션이라 건드리지 않음 (끊김 방지)
        if !KeepAlive.isRunning && !AudioPulseCoach.shared.isRunning { MediaPrivacy.prepareVaultPlayback() }
        let item = AVPlayerItem(url: url)
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(out)
        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        p.allowsExternalPlayback = false
        p.preventsDisplaySleepDuringVideoPlayback = false
        defer {
            p.pause()
            p.replaceCurrentItem(with: nil)
            MediaPrivacy.clearNowPlaying()
        }
        // 준비될 때까지 최대 8초
        for _ in 0..<80 {
            if item.status != .unknown { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard item.status == .readyToPlay else { return (nil, 0) }
        let d = item.duration.seconds
        let duration = d.isFinite && d > 0 ? d : 0
        // 3~5초 지점 (짧은 영상은 가운데)
        let t = duration > 0 ? min(seconds, duration / 2) : seconds
        _ = await p.seek(to: CMTime(seconds: t, preferredTimescale: 600),
                         toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
                         toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
        p.play()
        // 프레임이 나올 때까지 최대 6초
        for _ in 0..<60 {
            let now = item.currentTime()
            if out.hasNewPixelBuffer(forItemTime: now),
               let pb = out.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil),
               let cg = cgImage(pb) {
                return (cg, duration)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return (nil, duration)
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// 긴 변 480px로 줄여서 이미지로
    private static func cgImage(_ pb: CVPixelBuffer) -> CGImage? {
        var img = CIImage(cvPixelBuffer: pb)
        let longest = max(img.extent.width, img.extent.height)
        if longest > 480 {
            let s = 480 / longest
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        return context.createCGImage(img, from: img.extent.integral)
    }
}
