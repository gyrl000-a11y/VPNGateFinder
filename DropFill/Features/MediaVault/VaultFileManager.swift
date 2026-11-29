import AVFoundation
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

    /// 길이와 썸네일(10% 지점)을 만들어 item에 채움
    static func finalize(_ item: VaultMediaItem) async {
        let asset = AVURLAsset(url: item.fileURL)
        let dur = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let duration = dur.isFinite ? dur : 0
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        let at = CMTime(seconds: max(0, duration * 0.1), preferredTimescale: 600)
        var thumbName: String?
        if let cg = try? await gen.image(at: at).image,
           let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.7) {
            let name = item.id.uuidString + ".jpg"
            let url = thumbs.appendingPathComponent(name)
            if (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil {
                excludeFromBackup(url)
                thumbName = name
            }
        }
        await MainActor.run {
            item.durationSec = duration
            if let thumbName { item.thumbnailFileName = thumbName }
        }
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

/// 브라우저에서 찾은 영상 주소
struct DetectedMedia: Identifiable, Hashable {
    var url: URL
    var kind: Kind
    var pageTitle: String
    var id: String { url.absoluteString }

    enum Kind: String { case mp4, hls, blob }

    var canSave: Bool { kind != .blob }
}

/// 영상 내려받기: MP4는 URLSession, HLS(.m3u8)는 AVAssetDownloadURLSession
@MainActor
@Observable
final class VaultDownloader: NSObject {
    static let shared = VaultDownloader()

    struct Job: Identifiable {
        let id = UUID()
        var title: String
        var progress: Double = 0
        var failed: String?
        var done = false
    }

    private(set) var jobs: [Job] = []
    /// 완료되면 (파일 이름, HLS 여부, 원본) → 보관함에 기록
    @ObservationIgnored var onFinished: ((String, Bool, DetectedMedia) -> Void)?

    @ObservationIgnored private var mp4Tasks: [Int: (UUID, DetectedMedia)] = [:]
    @ObservationIgnored private var hlsTasks: [Int: (UUID, DetectedMedia)] = [:]
    @ObservationIgnored private var hlsLocations: [Int: URL] = [:]

    @ObservationIgnored private lazy var session: URLSession = {
        URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    }()
    @ObservationIgnored private lazy var hlsSession: AVAssetDownloadURLSession = {
        let cfg = URLSessionConfiguration.background(withIdentifier: "app.personal.dropfill.hls")
        return AVAssetDownloadURLSession(configuration: cfg, assetDownloadDelegate: self, delegateQueue: .main)
    }()

    /// cookies: 브라우저 세션 쿠키 (로그인이 필요한 영상용). userAgent·referer도 같이 보냄
    func download(_ m: DetectedMedia, cookies: [HTTPCookie], userAgent: String?, referer: URL?) {
        guard m.canSave else { return }
        VaultFiles.prepare()
        let job = Job(title: m.pageTitle.isEmpty ? (m.url.lastPathComponent) : m.pageTitle)
        jobs.insert(job, at: 0)
        var headers = HTTPCookie.requestHeaderFields(with: cookies.filter { cookieMatches($0, m.url) })
        if let ua = userAgent { headers["User-Agent"] = ua }
        if let r = referer { headers["Referer"] = r.absoluteString }

        switch m.kind {
        case .mp4:
            var req = URLRequest(url: m.url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let t = session.downloadTask(with: req)
            mp4Tasks[t.taskIdentifier] = (job.id, m)
            t.resume()
        case .hls:
            let asset = AVURLAsset(url: m.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let cfg = AVAssetDownloadConfiguration(asset: asset, title: job.title)
            let t = hlsSession.makeAssetDownloadTask(downloadConfiguration: cfg)
            hlsTasks[t.taskIdentifier] = (job.id, m)
            t.resume()
        case .blob:
            break
        }
    }

    func clearFinished() { jobs.removeAll { $0.done || $0.failed != nil } }

    private func cookieMatches(_ c: HTTPCookie, _ url: URL) -> Bool {
        guard let host = url.host else { return false }
        let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
        return host == d || host.hasSuffix("." + d)
    }

    private func update(_ jobID: UUID, _ change: (inout Job) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == jobID }) { change(&jobs[i]) }
    }
}

extension VaultDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        let p = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        MainActor.assumeIsolated {
            if let t = mp4Tasks[id] { update(t.0) { $0.progress = p } }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // 임시 파일은 이 함수가 끝나면 지워지므로 여기서 바로 옮김
        let name = UUID().uuidString + ".mp4"
        let dst = VaultFiles.media.appendingPathComponent(name)
        let ok = (try? FileManager.default.moveItem(at: location, to: dst)) != nil
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let id = downloadTask.taskIdentifier
        MainActor.assumeIsolated {
            guard let t = mp4Tasks.removeValue(forKey: id) else { return }
            let (jid, m) = t
            if ok && (200..<300).contains(status) {
                VaultFiles.protect(dst)
                update(jid) { $0.done = true; $0.progress = 1 }
                onFinished?(name, false, m)
            } else {
                try? FileManager.default.removeItem(at: dst)
                update(jid) { $0.failed = "내려받기 실패 (HTTP \(status))" }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let msg = error?.localizedDescription
        MainActor.assumeIsolated {
            if session === self.session {
                if let msg, let t = mp4Tasks.removeValue(forKey: id) { update(t.0) { $0.failed = msg } }
                return
            }
            guard let t = hlsTasks.removeValue(forKey: id) else { return }
            let (jid, m) = t
            if let msg {
                update(jid) { $0.failed = msg }
                return
            }
            guard let loc = hlsLocations.removeValue(forKey: id) else {
                update(jid) { $0.failed = "저장 위치를 못 찾음" }
                return
            }
            let name = UUID().uuidString + ".movpkg"
            let dst = VaultFiles.media.appendingPathComponent(name)
            do {
                try FileManager.default.moveItem(at: loc, to: dst)
                VaultFiles.protect(dst)
                update(jid) { $0.done = true; $0.progress = 1 }
                onFinished?(name, true, m)
            } catch {
                update(jid) { $0.failed = error.localizedDescription }
            }
        }
    }
}

extension VaultDownloader: AVAssetDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                                willDownloadTo location: URL) {
        let id = assetDownloadTask.taskIdentifier
        MainActor.assumeIsolated { hlsLocations[id] = location }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                                didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                                timeRangeExpectedToLoad: CMTimeRange) {
        let total = CMTimeGetSeconds(timeRangeExpectedToLoad.duration)
        let loaded = loadedTimeRanges.map { CMTimeGetSeconds($0.timeRangeValue.duration) }.reduce(0, +)
        let p = total > 0 ? loaded / total : 0
        let id = assetDownloadTask.taskIdentifier
        MainActor.assumeIsolated {
            if let t = hlsTasks[id] { update(t.0) { $0.progress = p } }
        }
    }
}
