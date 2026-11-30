import AVFoundation
import CoreMedia
import Foundation

/// MPEG-TS(HLS .ts 조각을 이어 붙인 파일) → MP4 재포장.
/// 다시 인코딩하지 않고 H.264/HEVC 영상 + AAC 소리를 그대로 옮긴다 (AVFoundation은 .ts 파일을 직접 재생하지 못함).
enum TSRemuxer {
    enum RemuxError: LocalizedError {
        case notTS, noSupportedStream, writer(String)
        var errorDescription: String? {
            switch self {
            case .notTS: return "TS 형식이 아니에요"
            case .noSupportedStream: return "지원하는 영상·소리 형식(H.264/HEVC·AAC)이 없어요"
            case .writer(let s): return "MP4로 바꾸지 못했어요: \(s)"
            }
        }
    }

    static func isTS(_ head: Data) -> Bool {
        head.count >= 189 && head[head.startIndex] == 0x47 && head[head.startIndex + 188] == 0x47
    }

    /// 파일 단위 변환. 오래 걸리므로 백그라운드에서 부른다.
    static func remux(input: URL, output: URL) throws {
        let fh = try FileHandle(forReadingFrom: input)
        defer { try? fh.close() }
        let demux = Demuxer()
        let writer = Writer(output: output)
        defer { writer.cancelIfNeeded() }
        var leftover = Data()
        var sawData = false
        while true {
            let chunk = try fh.read(upToCount: 188 * 4096) ?? Data()
            if chunk.isEmpty { break }
            var buf = leftover + chunk
            if !sawData {
                guard isTS(buf) else { throw RemuxError.notTS }
                sawData = true
            }
            var i = buf.startIndex
            while buf.endIndex - i >= 188 {
                if buf[i] != 0x47 {          // 동기 바이트가 어긋나면 다음 0x47을 찾음
                    i += 1
                    continue
                }
                demux.packet(buf[i..<(i + 188)])
                i += 188
            }
            leftover = Data(buf[i...])
            buf.removeAll(keepingCapacity: false)
            try writer.feed(demux)
        }
        demux.flushAll()
        try writer.feed(demux, force: true)
        try writer.finish(demux)
    }

    // MARK: - 샘플

    struct Sample {
        var data: Data
        var pts: Int64      // 90kHz, 펼친 값
        var dts: Int64
        var sync: Bool
    }

    // MARK: - TS 분해

    final class Demuxer {
        enum Codec { case h264, hevc, aac }

        var pmtPID: Int?
        var streams: [Int: Codec] = [:]
        var pes: [Int: Data] = [:]
        var video: [Sample] = []
        var audio: [Sample] = []
        var videoCodec: Codec?
        var videoFormat: CMFormatDescription?
        var audioFormat: CMFormatDescription?
        var expectsVideo: Bool { streams.values.contains { $0 != .aac } }
        var expectsAudio: Bool { streams.values.contains(.aac) }

        private var paramSets: [UInt8: Data] = [:]   // NAL 종류 → 마지막 SPS/PPS/VPS
        private var audioRest = Data()
        private var nextAudioPTS: Int64?
        private var lastRaw: [Int: Int64] = [:]
        private var wrapOffset: [Int: Int64] = [:]

        func packet(_ p: Data) {
            let b = [UInt8](p)
            let pusi = b[1] & 0x40 != 0
            let pid = Int(b[1] & 0x1F) << 8 | Int(b[2])
            let afc = (b[3] >> 4) & 0x3
            var off = 4
            if afc == 2 || afc == 0 { return }       // 내용 없음
            if afc == 3 { off += 1 + Int(b[4]) }
            guard off < 188 else { return }
            let payload = Data(b[off..<188])

            if pid == 0 {
                if pusi { parsePAT(payload) }
                return
            }
            if pid == pmtPID {
                if pusi { parsePMT(payload) }
                return
            }
            guard streams[pid] != nil else { return }
            if pusi {
                if let prev = pes[pid], !prev.isEmpty { handlePES(pid: pid, prev) }
                pes[pid] = payload
            } else {
                pes[pid, default: Data()].append(payload)
            }
        }

        func flushAll() {
            for (pid, d) in pes where !d.isEmpty { handlePES(pid: pid, d) }
            pes = [:]
        }

        private func parsePAT(_ d: Data) {
            let b = [UInt8](d)
            guard b.count > 1 else { return }
            let start = 1 + Int(b[0])                  // pointer field
            guard b.count >= start + 12 else { return }
            let sectionLength = Int(b[start + 1] & 0x0F) << 8 | Int(b[start + 2])
            var i = start + 8
            let end = min(b.count - 4, start + 3 + sectionLength - 4)
            while i + 4 <= end {
                let program = Int(b[i]) << 8 | Int(b[i + 1])
                let pid = Int(b[i + 2] & 0x1F) << 8 | Int(b[i + 3])
                if program != 0 { pmtPID = pid; return }
                i += 4
            }
        }

        private func parsePMT(_ d: Data) {
            let b = [UInt8](d)
            guard b.count > 1 else { return }
            let start = 1 + Int(b[0])
            guard b.count >= start + 12 else { return }
            let sectionLength = Int(b[start + 1] & 0x0F) << 8 | Int(b[start + 2])
            let infoLength = Int(b[start + 10] & 0x0F) << 8 | Int(b[start + 11])
            var i = start + 12 + infoLength
            let end = min(b.count - 4, start + 3 + sectionLength - 4)
            while i + 5 <= end {
                let type = b[i]
                let pid = Int(b[i + 1] & 0x1F) << 8 | Int(b[i + 2])
                let esLen = Int(b[i + 3] & 0x0F) << 8 | Int(b[i + 4])
                switch type {
                case 0x1B: streams[pid] = .h264
                case 0x24: streams[pid] = .hevc
                case 0x0F: streams[pid] = .aac
                default: break
                }
                i += 5 + esLen
            }
        }

        /// 33비트 타임스탬프가 넘쳐 0으로 돌아가는 것을 펼침
        private func unwrap(_ raw: Int64, pid: Int) -> Int64 {
            let full: Int64 = 1 << 33
            var off = wrapOffset[pid] ?? 0
            if let last = lastRaw[pid], raw + off < last - full / 2 { off += full }
            wrapOffset[pid] = off
            let v = raw + off
            lastRaw[pid] = v
            return v
        }

        private static func timestamp(_ b: [UInt8], _ i: Int) -> Int64 {
            var v = Int64(b[i] >> 1 & 0x07) << 30
            v |= Int64(b[i + 1]) << 22
            v |= Int64(b[i + 2] >> 1) << 15
            v |= Int64(b[i + 3]) << 7
            v |= Int64(b[i + 4] >> 1)
            return v
        }

        private func handlePES(pid: Int, _ d: Data) {
            let b = [UInt8](d)
            guard b.count > 9, b[0] == 0, b[1] == 0, b[2] == 1 else { return }
            let flags = b[7]
            let headerLen = Int(b[8])
            var pts: Int64?
            var dts: Int64?
            if flags & 0x80 != 0, b.count >= 14 { pts = unwrap(Self.timestamp(b, 9), pid: pid) }
            if flags & 0x40 != 0, b.count >= 19 { dts = unwrap(Self.timestamp(b, 14), pid: pid) }
            let start = 9 + headerLen
            guard start <= b.count else { return }
            let payload = Data(b[start...])
            switch streams[pid] {
            case .h264, .hevc:
                guard let pts else { return }
                videoAccessUnit(payload, codec: streams[pid]!, pts: pts, dts: dts ?? pts)
            case .aac:
                audioFrames(payload, pts: pts)
            default:
                break
            }
        }

        // MARK: 영상

        private func nalUnits(_ d: Data) -> [Data] {
            let b = [UInt8](d)
            var starts: [(Int, Int)] = []   // (시작 코드 위치, NAL 시작)
            var i = 0
            while i + 3 <= b.count {
                if b[i] == 0, b[i + 1] == 0 {
                    if b[i + 2] == 1 { starts.append((i, i + 3)); i += 3; continue }
                    if i + 4 <= b.count, b[i + 2] == 0, b[i + 3] == 1 { starts.append((i, i + 4)); i += 4; continue }
                }
                i += 1
            }
            var out: [Data] = []
            for (k, s) in starts.enumerated() {
                var end = k + 1 < starts.count ? starts[k + 1].0 : b.count
                while end > s.1, b[end - 1] == 0 { end -= 1 }   // 뒤에 붙은 0 제거
                if end > s.1 { out.append(Data(b[s.1..<end])) }
            }
            return out
        }

        private func videoAccessUnit(_ payload: Data, codec: Codec, pts: Int64, dts: Int64) {
            videoCodec = codec
            var avcc = Data()
            var sync = false
            for nal in nalUnits(payload) {
                guard let h = nal.first else { continue }
                let type: UInt8 = codec == .h264 ? h & 0x1F : (h >> 1) & 0x3F
                switch codec {
                case .h264:
                    if type == 9 { continue }                 // AUD
                    if type == 7 || type == 8 { paramSets[type] = nal }
                    if type == 5 { sync = true }
                case .hevc:
                    if type == 35 { continue }
                    if type == 32 || type == 33 || type == 34 { paramSets[type] = nal }
                    if (16...21).contains(type) { sync = true }
                case .aac:
                    break
                }
                var len = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
                avcc.append(nal)
            }
            guard !avcc.isEmpty else { return }
            if videoFormat == nil { videoFormat = makeVideoFormat(codec) }
            guard videoFormat != nil else { return }   // 첫 키프레임(SPS/PPS) 전 조각은 버림
            if video.isEmpty && !sync && videoFormat != nil && videoEmittedCount == 0 { return }
            video.append(Sample(data: avcc, pts: pts, dts: dts, sync: sync))
            videoEmittedCount += 1
        }
        private var videoEmittedCount = 0

        private func makeVideoFormat(_ codec: Codec) -> CMFormatDescription? {
            let keys: [UInt8] = codec == .h264 ? [7, 8] : [32, 33, 34]
            let sets = keys.compactMap { paramSets[$0] }
            guard sets.count == keys.count else { return nil }
            var fd: CMFormatDescription?
            let ptrs = sets.map { d -> UnsafeMutablePointer<UInt8> in
                let p = UnsafeMutablePointer<UInt8>.allocate(capacity: d.count)
                d.copyBytes(to: p, count: d.count)
                return p
            }
            defer { ptrs.forEach { $0.deallocate() } }
            let pointers = ptrs.map { UnsafePointer($0) }
            let sizes = sets.map(\.count)
            let status: OSStatus
            if codec == .h264 {
                status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
            } else {
                status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fd)
            }
            return status == noErr ? fd : nil
        }

        // MARK: 소리 (ADTS)

        private static let sampleRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

        private func audioFrames(_ payload: Data, pts: Int64?) {
            if let pts, audioRest.isEmpty { nextAudioPTS = pts }
            var b = [UInt8](audioRest + payload)
            audioRest = Data()
            var i = 0
            while i + 7 <= b.count {
                guard b[i] == 0xFF, b[i + 1] & 0xF0 == 0xF0 else { i += 1; continue }
                let protectionAbsent = b[i + 1] & 0x01 == 1
                let profile = Int(b[i + 2] >> 6)
                let srIndex = Int((b[i + 2] >> 2) & 0x0F)
                let channels = Int((b[i + 2] & 0x01) << 2 | (b[i + 3] >> 6))
                let frameLen = Int(b[i + 3] & 0x03) << 11 | Int(b[i + 4]) << 3 | Int(b[i + 5] >> 5)
                let header = protectionAbsent ? 7 : 9
                guard srIndex < Self.sampleRates.count, frameLen > header else { i += 1; continue }
                if i + frameLen > b.count { break }      // 다음 PES에 이어짐
                let rate = Self.sampleRates[srIndex]
                if audioFormat == nil { audioFormat = makeAudioFormat(profile: profile, srIndex: srIndex, rate: rate, channels: channels) }
                let frame = Data(b[(i + header)..<(i + frameLen)])
                let t = nextAudioPTS ?? 0
                audio.append(Sample(data: frame, pts: t, dts: t, sync: true))
                nextAudioPTS = t + Int64(1024 * 90_000 / rate)
                i += frameLen
            }
            if i < b.count { audioRest = Data(b[i...]) }
            b.removeAll()
        }

        private func makeAudioFormat(profile: Int, srIndex: Int, rate: Int, channels: Int) -> CMFormatDescription? {
            var asbd = AudioStreamBasicDescription(mSampleRate: Float64(rate), mFormatID: kAudioFormatMPEG4AAC,
                                                   mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024,
                                                   mBytesPerFrame: 0, mChannelsPerFrame: UInt32(max(1, channels)),
                                                   mBitsPerChannel: 0, mReserved: 0)
            // AudioSpecificConfig: 프로필(5) · 주파수 번호(4) · 채널(4)
            let objectType = profile + 1
            let asc: [UInt8] = [UInt8((objectType << 3) | (srIndex >> 1)),
                                UInt8(((srIndex & 1) << 7) | (max(1, channels) << 3))]
            var fd: CMFormatDescription?
            let status = asc.withUnsafeBytes { p in
                CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                               magicCookieSize: asc.count, magicCookie: p.baseAddress,
                                               extensions: nil, formatDescriptionOut: &fd)
            }
            return status == noErr ? fd : nil
        }
    }

    // MARK: - MP4 쓰기

    final class Writer {
        let output: URL
        private var writer: AVAssetWriter?
        private var videoInput: AVAssetWriterInput?
        private var audioInput: AVAssetWriterInput?
        private var base: Int64?
        private var finished = false

        init(output: URL) { self.output = output }

        /// 형식을 알게 되면 시작하고, 모인 샘플을 써 넣는다
        func feed(_ d: Demuxer, force: Bool = false) throws {
            if writer == nil {
                let videoReady = !d.expectsVideo || d.videoFormat != nil
                let audioReady = !d.expectsAudio || d.audioFormat != nil
                // 형식을 아직 모르면 조금 더 모음 (너무 많이 쌓였거나 파일 끝이면 있는 것만으로 시작)
                let tooMany = force || d.video.count + d.audio.count > 2000
                guard (videoReady && audioReady) || tooMany else { return }
                guard d.videoFormat != nil || d.audioFormat != nil else {
                    if tooMany { throw RemuxError.noSupportedStream }
                    return
                }
                try start(d)
            }
            drain(d)
            if let e = writer?.error { throw RemuxError.writer(e.localizedDescription) }
        }

        private func start(_ d: Demuxer) throws {
            try? FileManager.default.removeItem(at: output)
            let w = try AVAssetWriter(outputURL: output, fileType: .mp4)
            w.shouldOptimizeForNetworkUse = true
            if let vf = d.videoFormat {
                let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: vf)
                i.expectsMediaDataInRealTime = false
                if w.canAdd(i) { w.add(i); videoInput = i }
            }
            if let af = d.audioFormat {
                let i = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: af)
                i.expectsMediaDataInRealTime = false
                if w.canAdd(i) { w.add(i); audioInput = i }
            }
            guard w.startWriting() else { throw RemuxError.writer(w.error?.localizedDescription ?? "시작 실패") }
            let firsts = [d.video.first?.dts, d.audio.first?.dts].compactMap { $0 }
            base = firsts.min() ?? 0
            w.startSession(atSourceTime: .zero)
            writer = w
            if videoInput == nil { d.video.removeAll() }
            if audioInput == nil { d.audio.removeAll() }
        }

        /// 준비된 입력부터 시간 순으로 넣음. 둘 다 막히면 잠깐 기다리고, 한쪽이 비어 막히면 더 읽으러 돌아감
        private func drain(_ d: Demuxer) {
            guard let w = writer, w.status == .writing else { return }
            if videoInput == nil { d.video.removeAll() }
            if audioInput == nil { d.audio.removeAll() }
            var idle = 0
            while !d.video.isEmpty || !d.audio.isEmpty {
                var progressed = false
                if let vi = videoInput, !d.video.isEmpty, vi.isReadyForMoreMediaData {
                    if append(d.video.removeFirst(), to: vi, format: d.videoFormat) { progressed = true }
                }
                if let ai = audioInput, !d.audio.isEmpty, ai.isReadyForMoreMediaData {
                    if append(d.audio.removeFirst(), to: ai, format: d.audioFormat) { progressed = true }
                }
                if w.status != .writing { return }
                if progressed { idle = 0; continue }
                // 한쪽 큐가 비었는데 다른 쪽이 막혀 있으면 → 더 읽어서 채워야 함
                if d.video.isEmpty || d.audio.isEmpty, videoInput != nil, audioInput != nil { return }
                idle += 1
                if idle > 20_000 { return }      // 약 10초
                usleep(500)
            }
        }

        private func append(_ s: Sample, to input: AVAssetWriterInput, format: CMFormatDescription?) -> Bool {
            guard let format, let b = base else { return false }
            let pts = CMTime(value: max(0, s.pts - b), timescale: 90_000)
            let dts = CMTime(value: max(0, s.dts - b), timescale: 90_000)
            guard let sb = sampleBuffer(s.data, format: format, pts: pts, dts: dts, sync: s.sync) else { return true }
            return input.append(sb)
        }

        private func sampleBuffer(_ data: Data, format: CMFormatDescription, pts: CMTime, dts: CMTime, sync: Bool) -> CMSampleBuffer? {
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                                                     blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                     offsetToData: 0, dataLength: data.count, flags: 0,
                                                     blockBufferOut: &block) == noErr, let block else { return nil }
            let ok = data.withUnsafeBytes { p in
                CMBlockBufferReplaceDataBytes(with: p.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                              dataLength: data.count) == noErr
            }
            guard ok else { return nil }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: dts)
            var size = data.count
            var sb: CMSampleBuffer?
            guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb) == noErr,
                  let sb else { return nil }
            if !sync, let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
               CFArrayGetCount(arr) > 0 {
                let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            return sb
        }

        /// 남은 샘플을 모두 넣고 마무리. 먼저 비는 쪽은 끝났다고 알려야 다른 쪽이 막히지 않음
        func finish(_ d: Demuxer) throws {
            guard let w = writer else { throw RemuxError.noSupportedStream }
            var videoDone = videoInput == nil, audioDone = audioInput == nil
            var idle = 0
            while w.status == .writing {
                if d.video.isEmpty && !videoDone { videoInput?.markAsFinished(); videoDone = true }
                if d.audio.isEmpty && !audioDone { audioInput?.markAsFinished(); audioDone = true }
                if videoDone && audioDone { break }
                var progressed = false
                if let vi = videoInput, !d.video.isEmpty, vi.isReadyForMoreMediaData {
                    progressed = append(d.video.removeFirst(), to: vi, format: d.videoFormat) || progressed
                }
                if let ai = audioInput, !d.audio.isEmpty, ai.isReadyForMoreMediaData {
                    progressed = append(d.audio.removeFirst(), to: ai, format: d.audioFormat) || progressed
                }
                if progressed { idle = 0; continue }
                idle += 1
                if idle > 20_000 { break }
                usleep(500)
            }
            if !videoDone { videoInput?.markAsFinished() }
            if !audioDone { audioInput?.markAsFinished() }
            let sem = DispatchSemaphore(value: 0)
            w.finishWriting { sem.signal() }
            sem.wait()
            finished = true
            if w.status != .completed { throw RemuxError.writer(w.error?.localizedDescription ?? "마무리 실패") }
        }

        func cancelIfNeeded() {
            if !finished, let w = writer, w.status == .writing { w.cancelWriting() }
        }
    }
}
