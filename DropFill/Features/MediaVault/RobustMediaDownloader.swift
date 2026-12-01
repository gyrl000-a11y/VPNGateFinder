import AVFoundation
import Foundation
import Observation
import WebKit

/// 4단계 브라우저 내부 추출을 해 주는 쪽 (스텔스 브라우저)
@MainActor
protocol PageFetchBridge: AnyObject {
    /// 재생목록·키·조각처럼 작은 파일을 브라우저 세션으로 읽음
    func pageFetchSmall(_ url: URL, range: String?, frame: WKFrameInfo?) async throws -> Data
    /// 큰 파일을 2MB씩 받아 파일에 이어 씀. 받은 바이트 수를 돌려줌
    func pageStream(_ url: URL, frame: WKFrameInfo?, to file: URL, progress: @escaping (Int64) -> Void) async throws -> Int64
}

enum DownloadError: LocalizedError {
    case http(Int)
    case notMedia(String)
    case notPlaylist
    case empty
    case drm
    case closed
    case other(String)

    var errorDescription: String? {
        switch self {
        case .http(let c): return "HTTP \(c)"
        case .notMedia(let t): return "영상이 아닌 응답(\(t))"
        case .notPlaylist: return "재생목록(.m3u8)이 아님"
        case .empty: return "받은 내용이 비어 있음"
        case .drm: return "DRM(FairPlay 등)으로 보호된 영상이라 저장할 수 없어요"
        case .closed: return "브라우저가 닫혀 있음"
        case .other(let s): return s
        }
    }
}

/// 조각을 받는 방법 (네이티브 URLSession / 브라우저 내부)
protocol SegmentFetcher: Sendable {
    func data(_ url: URL, range: HLSPlaylist.ByteRange?) async throws -> Data
}

/// 브라우저 세션의 쿠키·Referer·Origin·User-Agent를 그대로 실어 보내는 URLSession
struct NativeFetcher: SegmentFetcher, @unchecked Sendable {
    let cookies: [HTTPCookie]
    let headers: [String: String]

    func request(_ url: URL, range: HLSPlaylist.ByteRange? = nil) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 30)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in HTTPCookie.requestHeaderFields(with: cookies.filter { Self.matches($0, url) }) {
            r.setValue(v, forHTTPHeaderField: k)
        }
        if let range { r.setValue(range.header, forHTTPHeaderField: "Range") }
        return r
    }

    func data(_ url: URL, range: HLSPlaylist.ByteRange?) async throws -> Data {
        let (d, resp) = try await URLSession.shared.data(for: request(url, range: range))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(code) else { throw DownloadError.http(code) }
        return d
    }

    static func matches(_ c: HTTPCookie, _ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let d = (c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain).lowercased()
        guard host == d || host.hasSuffix("." + d) else { return false }
        if c.isSecure && url.scheme != "https" { return false }
        return url.path.isEmpty || url.path.hasPrefix(c.path) || c.path == "/"
    }
}

/// 브라우저 안 fetch로 받기 (4단계)
struct PageFetcher: SegmentFetcher, @unchecked Sendable {
    weak var bridge: (any PageFetchBridge)?
    let frame: WKFrameInfo?

    func data(_ url: URL, range: HLSPlaylist.ByteRange?) async throws -> Data {
        guard let b = bridge else { throw DownloadError.closed }
        return try await b.pageFetchSmall(url, range: range?.header, frame: frame)
    }
}

/// 영상 다운로더: 4단계 자동 폴백
///  1단계 풀 헤더 직접 다운로드 (URLSession)
///  2단계 HLS 재생목록 직접 해석 → 조각 병렬(6개)·3회 재시도 → AES-128 복호화 → 하나의 MP4로
///  3단계 AVAssetDownloadURLSession (오프라인 패키지)
///  4단계 브라우저 안에서 세션·캐시로 직접 읽어 2MB씩 넘겨받기 (blob: 포함)
@MainActor
@Observable
final class RobustMediaDownloader: NSObject {
    static let shared = RobustMediaDownloader()

    struct Job: Identifiable {
        let id = UUID()
        var title: String
        var progress: Double = 0
        var stage = "준비 중"
        var failed: String?
        var done = false
    }

    private(set) var jobs: [Job] = []
    /// 보관함을 열어 보기 전까지 새로 저장된 영상 수 (앱 안 배지만. 시스템 알림은 보내지 않음)
    var unseenFinished = 0
    /// 완료되면 (파일 이름, 오프라인 패키지 여부, 원본) → 보관함에 기록
    @ObservationIgnored var onFinished: ((String, Bool, DetectedMedia) -> Void)?

    @ObservationIgnored private var assetWaiters: [Int: CheckedContinuation<URL, Error>] = [:]
    @ObservationIgnored private var assetLocations: [Int: URL] = [:]
    @ObservationIgnored private var assetJobs: [Int: UUID] = [:]
    @ObservationIgnored private lazy var assetSession: AVAssetDownloadURLSession = {
        let cfg = URLSessionConfiguration.background(withIdentifier: "app.personal.dropfill.hls")
        return AVAssetDownloadURLSession(configuration: cfg, assetDownloadDelegate: self, delegateQueue: .main)
    }()

    func clearFinished() { jobs.removeAll { $0.done || $0.failed != nil } }

    /// variant: HLS 마스터 재생목록에서 고른 화질 (nil이면 가장 높은 화질)
    func download(_ m: DetectedMedia, variant: HLSPlaylist.Variant? = nil, cookies: [HTTPCookie],
                  headers: [String: String], bridge: (any PageFetchBridge)?, frame: WKFrameInfo?) {
        let job = Job(title: m.pageTitle.isEmpty ? (m.url.host ?? "영상") : m.pageTitle)
        jobs.insert(job, at: 0)
        let native = NativeFetcher(cookies: cookies, headers: headers)
        let page = PageFetcher(bridge: bridge, frame: frame)
        Task { await run(job.id, m, variant: variant, native: native, page: page) }
    }

    // MARK: 파이프라인

    private func run(_ jid: UUID, _ m: DetectedMedia, variant: HLSPlaylist.Variant?, native: NativeFetcher, page: PageFetcher) async {
        VaultFiles.prepare()
        var errors: [String] = []
        func note(_ stage: String, _ e: Error) { errors.append("\(stage): \(e.localizedDescription)") }

        switch m.kind {
        case .file:
            update(jid) { $0.stage = "1단계: 직접 내려받기"; $0.progress = 0 }
            do { return finish(jid, try await directDownload(m.url, native: native, jid: jid), package: false, m) }
            catch { note("1단계", error) }
        case .hls:
            do { return finish(jid, try await hlsDownload(m.url, variant: variant, fetcher: native, jid: jid, label: "2단계"), package: false, m) }
            catch DownloadError.drm { return fail(jid, DownloadError.drm.localizedDescription) }
            catch { note("2단계", error) }
            update(jid) { $0.stage = "3단계: AVAsset 오프라인 패키지"; $0.progress = 0 }
            do { return finish(jid, try await assetDownload(m.url, native: native, jid: jid), package: true, m) }
            catch { note("3단계", error) }
        case .blob:
            break
        }

        // 4단계: 브라우저 안에서 직접
        guard let bridge = page.bridge else {
            errors.append("4단계: 브라우저가 닫혀 있어요 (브라우저를 연 채로 다시 시도)")
            return fail(jid, errors.joined(separator: "\n"))
        }
        if m.kind == .hls {
            do { return finish(jid, try await hlsDownload(m.url, variant: variant, fetcher: page, jid: jid, label: "4단계"), package: false, m) }
            catch { note("4단계", error) }
        } else {
            update(jid) { $0.stage = "4단계: 브라우저 캐시 강제 추출 중"; $0.progress = 0 }
            let tmp = workDir(jid).appendingPathComponent("page.bin")
            do {
                let n = try await bridge.pageStream(m.url, frame: page.frame, to: tmp) { [weak self] bytes in
                    self?.update(jid) {
                        $0.stage = "4단계: 브라우저 캐시 강제 추출 중 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
                    }
                }
                guard n > 0 else { throw DownloadError.empty }
                let out = try await Task.detached { try Self.finalizeSingleFile(tmp) }.value
                return finish(jid, out, package: false, m)
            } catch {
                note("4단계", error)
            }
        }
        fail(jid, errors.joined(separator: "\n"))
    }

    // MARK: 1단계

    private func directDownload(_ url: URL, native: NativeFetcher, jid: UUID) async throws -> URL {
        let dst = workDir(jid).appendingPathComponent("direct.bin")
        let fetcher = FileFetcher(destination: dst) { [weak self] done, total in
            Task { @MainActor in
                self?.update(jid) {
                    $0.progress = total > 0 ? Double(done) / Double(total) : 0
                    $0.stage = "1단계: 직접 내려받기 · " + ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
                }
            }
        }
        let resp = try await fetcher.run(native.request(url))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(code) else { throw DownloadError.http(code) }
        let type = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if type.hasPrefix("text/html") || type.hasPrefix("application/json") { throw DownloadError.notMedia(type) }
        return try await Task.detached { try Self.finalizeSingleFile(dst) }.value
    }

    // MARK: 2단계 (4단계에서도 받는 방법만 바꿔 재사용)

    private func hlsDownload(_ url: URL, variant: HLSPlaylist.Variant?, fetcher: any SegmentFetcher,
                             jid: UUID, label: String) async throws -> URL {
        update(jid) { $0.stage = "\(label): 재생목록 읽는 중"; $0.progress = 0 }
        var pl = try await playlist(url, fetcher)
        var audioPL: HLSPlaylist?
        if pl.isMaster {
            guard let v = variant ?? pl.sortedVariants.first else { throw DownloadError.empty }
            if let r = pl.audioRendition(for: v) { audioPL = try await playlist(r.url, fetcher) }
            pl = try await playlist(v.url, fetcher)
        }
        guard !pl.segments.isEmpty else { throw DownloadError.empty }
        if pl.usesDRM || audioPL?.usesDRM == true { throw DownloadError.drm }

        let dir = workDir(jid)
        let total = pl.segments.count + (audioPL?.segments.count ?? 0)
        let counter = SegmentCounter()
        let report: @Sendable () -> Void = { [weak self] in
            let n = counter.increment()
            Task { @MainActor in
                self?.update(jid) {
                    $0.progress = Double(n) / Double(max(total, 1))
                    $0.stage = "\(label): HLS 세그먼트 \(n)/\(total)"
                }
            }
        }
        let video = try await Self.fetchAll(pl, fetcher: fetcher, into: dir.appendingPathComponent("video.bin"), report: report)
        var audio: URL?
        if let a = audioPL {
            audio = try await Self.fetchAll(a, fetcher: fetcher, into: dir.appendingPathComponent("audio.bin"), report: report)
        }
        update(jid) { $0.stage = "\(label): MP4로 합치는 중"; $0.progress = 1 }
        return try await Self.assemble(video: video, audio: audio, dir: dir)
    }

    private func playlist(_ url: URL, _ f: any SegmentFetcher) async throws -> HLSPlaylist {
        let d = try await Self.retry { try await f.data(url, range: nil) }
        guard let text = String(data: d, encoding: .utf8), text.contains("#EXTM3U") else { throw DownloadError.notPlaylist }
        return HLSPlaylist.parse(text, base: url)
    }

    /// 조각을 동시에 6개까지 받아 순서대로 하나의 파일로 이어 붙임 (AES-128이면 복호화)
    nonisolated static func fetchAll(_ pl: HLSPlaylist, fetcher: any SegmentFetcher, into out: URL,
                                     report: @escaping @Sendable () -> Void) async throws -> URL {
        let fm = FileManager.default
        let partsDir = out.deletingPathExtension().appendingPathExtension("parts")
        try? fm.removeItem(at: partsDir)
        try fm.createDirectory(at: partsDir, withIntermediateDirectories: true)

        // 키는 먼저 한 번씩만 받음
        var keys: [URL: Data] = [:]
        for k in Set(pl.segments.compactMap { $0.key?.uri }) {
            keys[k] = try await retry { try await fetcher.data(k, range: nil) }
        }

        let segs = pl.segments
        let keyMap = keys
        let work: @Sendable (Int) async throws -> Void = { i in
            let s = segs[i]
            var d = try await retry { try await fetcher.data(s.url, range: s.range) }
            if let k = s.key, k.method.uppercased() == "AES-128", let uri = k.uri, let key = keyMap[uri] {
                guard let plain = HLSPlaylist.decryptAES128(d, key: key, iv: k.iv ?? HLSPlaylist.defaultIV(sequence: s.sequence)) else {
                    throw DownloadError.other("조각 \(i + 1) 복호화 실패")
                }
                d = plain
            }
            try d.write(to: partsDir.appendingPathComponent(String(format: "%06d", i)))
            report()
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            while next < min(6, segs.count) {
                let i = next
                next += 1
                group.addTask { try await work(i) }
            }
            while try await group.next() != nil {
                if next < segs.count {
                    let i = next
                    next += 1
                    group.addTask { try await work(i) }
                }
            }
        }

        // 순서대로 이어 붙이기 (fMP4면 초기화 조각을 맨 앞에)
        try? fm.removeItem(at: out)
        fm.createFile(atPath: out.path, contents: nil)
        let h = try FileHandle(forWritingTo: out)
        defer { try? h.close() }
        if let initURL = pl.initSegment {
            try h.write(contentsOf: try await retry { try await fetcher.data(initURL, range: pl.initRange) })
        }
        for i in 0..<segs.count {
            let p = partsDir.appendingPathComponent(String(format: "%06d", i))
            try h.write(contentsOf: try Data(contentsOf: p))
            try? fm.removeItem(at: p)
        }
        try? fm.removeItem(at: partsDir)
        return out
    }

    nonisolated static func retry<T: Sendable>(_ times: Int = 3, _ op: @Sendable () async throws -> T) async throws -> T {
        var last: Error = DownloadError.empty
        for n in 0..<times {
            do { return try await op() } catch {
                last = error
                if case DownloadError.http(let c) = error, c == 403 || c == 404 || c == 410 { break }
                try? await Task.sleep(for: .milliseconds(400 * (n + 1)))
            }
        }
        throw last
    }

    // MARK: 합치기 (백그라운드)

    enum Container { case ts, fmp4, adts, other }

    nonisolated static func container(of url: URL) -> Container {
        guard let h = try? FileHandle(forReadingFrom: url), let head = try? h.read(upToCount: 400) else { return .other }
        try? h.close()
        if TSRemuxer.isTS(head) { return .ts }
        if head.count >= 8 {
            let box = String(decoding: head[4..<8], as: UTF8.self)
            if ["ftyp", "styp", "moof", "moov", "sidx"].contains(box) { return .fmp4 }
        }
        if head.starts(with: [0x49, 0x44, 0x33]) || (head.count > 1 && head[0] == 0xFF && head[1] & 0xF0 == 0xF0) { return .adts }
        return .other
    }

    /// 받은 조각 묶음 → 재생 가능한 MP4 하나
    nonisolated static func assemble(video: URL, audio: URL?, dir: URL) async throws -> URL {
        let v = try await Task.detached(priority: .userInitiated) { try playable(video, dir: dir, name: "v") }.value
        guard let audio else { return v }
        let a = try await Task.detached(priority: .userInitiated) { try playable(audio, dir: dir, name: "a") }.value
        return try await merge(video: v, audio: a, out: dir.appendingPathComponent("merged.mp4"))
    }

    nonisolated static func playable(_ url: URL, dir: URL, name: String) throws -> URL {
        let fm = FileManager.default
        switch container(of: url) {
        case .ts:
            let out = dir.appendingPathComponent(name + ".mp4")
            try TSRemuxer.remux(input: url, output: out)
            try? fm.removeItem(at: url)
            return out
        case .fmp4, .other:
            let out = dir.appendingPathComponent(name + ".mp4")
            try? fm.removeItem(at: out)
            try fm.moveItem(at: url, to: out)
            return out
        case .adts:
            let out = dir.appendingPathComponent(name + ".aac")
            try? fm.removeItem(at: out)
            try fm.moveItem(at: url, to: out)
            return out
        }
    }

    /// 영상·소리 재생목록이 따로인 HLS: 다시 인코딩하지 않고 한 파일로 합침
    nonisolated static func merge(video: URL, audio: URL, out: URL) async throws -> URL {
        let comp = AVMutableComposition()
        let va = AVURLAsset(url: video), aa = AVURLAsset(url: audio)
        let duration = try await va.load(.duration)
        if let vt = try await va.loadTracks(withMediaType: .video).first,
           let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try ct.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: vt, at: .zero)
            ct.preferredTransform = try await vt.load(.preferredTransform)
        }
        if let at = try await aa.loadTracks(withMediaType: .audio).first,
           let ct = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let ad = try await aa.load(.duration)
            try ct.insertTimeRange(CMTimeRange(start: .zero, duration: min(ad, duration)), of: at, at: .zero)
        }
        guard let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            throw DownloadError.other("합치기를 시작하지 못했어요")
        }
        try? FileManager.default.removeItem(at: out)
        try await ex.export(to: out, as: .mp4)
        try? FileManager.default.removeItem(at: video)
        try? FileManager.default.removeItem(at: audio)
        return out
    }

    /// 1·4단계로 받은 단일 파일: TS면 MP4로 바꾸고, 아니면 확장자만 맞춤
    nonisolated static func finalizeSingleFile(_ url: URL) throws -> URL {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw DownloadError.empty }
        if let h = try? FileHandle(forReadingFrom: url), let head = try? h.read(upToCount: 64) {
            try? h.close()
            let s = String(decoding: head, as: UTF8.self).lowercased()
            if s.contains("<!doctype") || s.contains("<html") { throw DownloadError.notMedia("HTML 페이지") }
            if s.hasPrefix("#extm3u") { throw DownloadError.notMedia("재생목록") }
        }
        let dir = url.deletingLastPathComponent()
        if container(of: url) == .ts {
            let out = dir.appendingPathComponent("single.mp4")
            try TSRemuxer.remux(input: url, output: out)
            try? FileManager.default.removeItem(at: url)
            return out
        }
        let webm = { () -> Bool in
            guard let h = try? FileHandle(forReadingFrom: url), let b = try? h.read(upToCount: 4) else { return false }
            try? h.close()
            return b == Data([0x1A, 0x45, 0xDF, 0xA3])
        }()
        let out = dir.appendingPathComponent(webm ? "single.webm" : "single.mp4")
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: url, to: out)
        return out
    }

    // MARK: 3단계

    private func assetDownload(_ url: URL, native: NativeFetcher, jid: UUID) async throws -> URL {
        var headers = native.headers
        for (k, v) in HTTPCookie.requestHeaderFields(with: native.cookies.filter { NativeFetcher.matches($0, url) }) {
            headers[k] = v
        }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let cfg = AVAssetDownloadConfiguration(asset: asset, title: jobs.first { $0.id == jid }?.title ?? "영상")
        let task = assetSession.makeAssetDownloadTask(downloadConfiguration: cfg)
        assetJobs[task.taskIdentifier] = jid
        return try await withCheckedThrowingContinuation { c in
            assetWaiters[task.taskIdentifier] = c
            task.resume()
        }
    }

    // MARK: 마무리

    private func finish(_ jid: UUID, _ file: URL, package: Bool, _ m: DetectedMedia) {
        let ext = file.pathExtension.isEmpty ? "mp4" : file.pathExtension
        let name = UUID().uuidString + "." + ext
        let dst = VaultFiles.media.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: file, to: dst)
            VaultFiles.protect(dst)
            try? FileManager.default.removeItem(at: workDir(jid))
            update(jid) { $0.done = true; $0.progress = 1; $0.stage = "완료" }
            unseenFinished += 1
            onFinished?(name, package, m)
        } catch {
            fail(jid, "보관함에 옮기지 못했어요: \(error.localizedDescription)")
        }
    }

    private func fail(_ jid: UUID, _ message: String) {
        try? FileManager.default.removeItem(at: workDir(jid))
        update(jid) { $0.failed = message.isEmpty ? "저장하지 못했어요" : message; $0.stage = "실패" }
    }

    private func workDir(_ jid: UUID) -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("dl-" + jid.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func update(_ jid: UUID, _ change: (inout Job) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == jid }) { change(&jobs[i]) }
    }
}

/// 받은 조각 수 (여러 작업에서 동시에 올림)
final class SegmentCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}

/// 진행률을 알려 주는 단일 파일 다운로드 (임시 파일을 바로 옮김)
final class FileFetcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<URLResponse, Error>?
    private var moveError: Error?

    init(destination: URL, progress: @escaping (Int64, Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ request: URLRequest) async throws -> URLResponse {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { c in
            continuation = c
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let c = continuation
        continuation = nil
        if let e = error ?? moveError { c?.resume(throwing: e) }
        else if let r = task.response { c?.resume(returning: r) }
        else { c?.resume(throwing: DownloadError.empty) }
    }
}

extension RobustMediaDownloader: AVAssetDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        let id = assetDownloadTask.taskIdentifier
        MainActor.assumeIsolated { assetLocations[id] = location }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                                didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                                timeRangeExpectedToLoad: CMTimeRange) {
        let total = CMTimeGetSeconds(timeRangeExpectedToLoad.duration)
        let loaded = loadedTimeRanges.map { CMTimeGetSeconds($0.timeRangeValue.duration) }.reduce(0, +)
        let p = total > 0 ? loaded / total : 0
        let id = assetDownloadTask.taskIdentifier
        MainActor.assumeIsolated {
            if let jid = assetJobs[id] {
                update(jid) { $0.progress = p; $0.stage = "3단계: AVAsset 오프라인 패키지 \(Int(p * 100))%" }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let err = error
        MainActor.assumeIsolated {
            assetJobs[id] = nil
            guard let c = assetWaiters.removeValue(forKey: id) else { return }
            let loc = assetLocations.removeValue(forKey: id)
            if let err { c.resume(throwing: err); return }
            guard let loc else { c.resume(throwing: DownloadError.other("저장 위치를 못 찾음")); return }
            c.resume(returning: loc)
        }
    }
}

/// 예전 이름 (보관함 화면·개인 탭이 이 이름으로 부름)
typealias VaultDownloader = RobustMediaDownloader
