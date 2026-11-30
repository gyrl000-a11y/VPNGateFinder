import AVFoundation
import Foundation
import SwiftUI

/// 박자 찾기 계산 (순수 함수, 테스트 가능)
enum TempoMath {
    /// 소리 세기 변화(온셋) 곡선 → BPM과 첫 박 위치(초)
    /// envelope: hop초 간격의 값. 60~180 BPM 사이 자기상관이 가장 큰 박자를 고른다 (100~130 근처를 살짝 우대)
    static func estimate(envelope env: [Double], hop: Double) -> (bpm: Double, firstBeat: Double)? {
        let n = env.count
        guard n > 64, hop > 0 else { return nil }
        let mean = env.reduce(0, +) / Double(n)
        let x = env.map { max(0, $0 - mean) }
        var best = (bpm: 0.0, score: 0.0)
        var bpm = 60.0
        while bpm <= 180 {
            let lag = 60 / bpm / hop
            let l0 = Int(lag), frac = lag - Double(l0)
            guard l0 >= 1, l0 + 1 < n else { bpm += 0.5; continue }
            var s = 0.0
            for i in 0..<(n - l0 - 1) {
                let shifted = x[i + l0] * (1 - frac) + x[i + l0 + 1] * frac
                s += x[i] * shifted
            }
            s /= Double(n - l0)
            // 사람이 느끼는 박자(100~130)를 조금 우대해 절반·두 배 박자 오인을 줄임
            let prior = exp(-pow(log2(bpm / 115), 2) / 0.5)
            let score = s * (0.6 + 0.4 * prior)
            if score > best.score { best = (bpm, score) }
            bpm += 0.5
        }
        guard best.bpm > 0 else { return nil }
        // 첫 박: 한 박 길이 안에서 박자 격자에 온셋이 가장 많이 걸리는 위치
        let period = 60 / best.bpm / hop
        var bestPhase = 0.0, bestSum = -1.0
        let steps = max(1, Int(period))
        for p in 0..<steps {
            var sum = 0.0
            var k = Double(p)
            while Int(k) < n { sum += x[Int(k)]; k += period }
            if sum > bestSum { bestSum = sum; bestPhase = Double(p) }
        }
        return (best.bpm, bestPhase * hop)
    }

    /// PCM(모노) → 온셋 곡선 (짧은 구간 에너지의 로그 증가분)
    static func onsetEnvelope(_ samples: [Float], frame: Int = 512, hopSize: Int = 256) -> [Double] {
        guard samples.count > frame else { return [] }
        var energies: [Double] = []
        var i = 0
        while i + frame <= samples.count {
            var e = 0.0
            for j in i..<(i + frame) { e += Double(samples[j] * samples[j]) }
            energies.append(log(1e-9 + e / Double(frame)))
            i += hopSize
        }
        var out = [0.0]
        for k in 1..<energies.count { out.append(max(0, energies[k] - energies[k - 1])) }
        return out
    }
}

/// 영상 파일의 소리에서 BPM 찾기 (앞 90초만, 결과는 영상별로 기억)
enum MusicTempoDetector {
    static let sampleRate = 11_025.0

    static func cached(_ id: UUID) -> (Double, Double)? {
        guard let d = UserDefaults.standard.array(forKey: "musicBPM.\(id.uuidString)") as? [Double], d.count == 2 else { return nil }
        return (d[0], d[1])
    }

    static func detect(url: URL, id: UUID) async -> (bpm: Double, firstBeat: Double)? {
        if let c = cached(id) { return c }
        let result = await Task.detached(priority: .userInitiated) { () -> (Double, Double)? in
            guard let samples = try? await readMono(url: url, seconds: 90), samples.count > Int(sampleRate * 8) else { return nil }
            let env = TempoMath.onsetEnvelope(samples)
            return TempoMath.estimate(envelope: env, hop: 256 / sampleRate).map { ($0.bpm, $0.firstBeat) }
        }.value
        if let r = result { UserDefaults.standard.set([r.0, r.1], forKey: "musicBPM.\(id.uuidString)") }
        return result.map { (bpm: $0.0, firstBeat: $0.1) }
    }

    static func readMono(url: URL, seconds: Double) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
        ])
        guard reader.canAdd(out) else { return [] }
        reader.add(out)
        guard reader.startReading() else { return [] }
        var samples: [Float] = []
        samples.reserveCapacity(Int(sampleRate * seconds))
        while let sb = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sb) {
            let len = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: len / 4)
            chunk.withUnsafeMutableBytes { p in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: p.baseAddress!)
            }
            samples += chunk
        }
        return samples
    }
}

/// 영상 위 테두리 빛(페이스 메이커) 설정: 박자 방식 · 고정 BPM · 음악 맞춤 · 색 · 세기
struct PacerCustomizeSheet: View {
    @Bindable var engine: RhythmPacerEngine
    let media: (id: UUID, url: URL)?
    @Environment(\.dismiss) private var dismiss
    @State private var analyzing = false
    @State private var analyzeFailed = false

    var body: some View {
        NavigationStack {
            OLEDScroll {
                BentoCard {
                    SectionHeaderRow("박자 정하는 방식", term: "BPM")
                    ChipPicker(options: RhythmPacerEngine.Source.allCases, selection: $engine.source,
                               title: { $0.title }, color: AppTheme.neonViolet)
                    MicroCaption(caption)
                    if engine.source == .preset {
                        ChipPicker(options: RhythmPreset.allCases, selection: $engine.preset, title: { $0.title }, color: AppTheme.neonCyan)
                        MicroCaption(engine.preset.detail)
                    }
                    if engine.source == .custom {
                        SliderRow(title: "고정 템포", caption: "1분에 몇 번 빛날지예요.", value: $engine.customBPM, range: 40...200, step: 1,
                                  format: { "\(Int($0)) BPM" }, tint: AppTheme.neonViolet)
                    }
                    if engine.source == .music {
                        if let b = engine.musicBPM {
                            ValueRow(title: "찾은 음악 템포", value: "\(Int(b.rounded())) BPM", valueColor: AppTheme.neonGreen)
                            HStack(spacing: 10) {
                                PrimaryActionButton(title: "절반", color: AppTheme.textPrimary, filled: false) { engine.musicBPM = b / 2 }
                                PrimaryActionButton(title: "두 배", color: AppTheme.textPrimary, filled: false) { engine.musicBPM = b * 2 }
                            }
                            MicroCaption("빛이 박자의 반이나 두 배로 느껴지면 눌러서 맞춰요.")
                        } else if analyzing {
                            HStack { ProgressView(); MicroCaption("영상 소리에서 박자를 찾는 중…") }
                        } else if analyzeFailed {
                            MicroCaption("이 영상에서 박자를 못 찾았어요 (소리가 없거나 박자가 뚜렷하지 않음). 고정 BPM을 써 보세요.",
                                         color: AppTheme.neonAmber)
                        }
                    }
                }
                BentoCard {
                    SectionHeaderRow("빛 모양")
                    Text(verbatim: "색").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                    ChipPicker(options: Array(PacerColors.options.indices), selection: $engine.colorIndex,
                               title: { PacerColors.options[$0].name }, color: AppTheme.neonPink)
                    SliderRow(title: "세기", caption: "낮추면 은은하게, 높이면 또렷하게 번쩍여요.", value: $engine.intensity,
                              range: 0.2...1, step: 0.05, format: { "\(Int($0 * 100))%" }, tint: AppTheme.neonPink)
                    Hairline()
                    ToggleRow(title: "테두리 빛", isOn: $engine.edgePulse, tint: AppTheme.neonPink)
                    ToggleRow(title: "진동", isOn: $engine.haptic, tint: AppTheme.neonPink)
                    ToggleRow(title: "이어폰 톤", caption: "이어폰이 연결돼 있을 때만 소리가 나요.", isOn: $engine.audio, tint: AppTheme.neonPink)
                }
            }
            .navigationTitle("페이스 메이커")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(AppTheme.bgBase)
        .onChange(of: engine.source) { _, s in if s == .music { analyze() } }
        .onAppear { if engine.source == .music && engine.musicBPM == nil { analyze() } }
    }

    private var caption: String {
        switch engine.source {
        case .preset: return "점점 빨라지기·파도·랜덤·임계점 브레이크 같은 정해진 흐름을 따라가요."
        case .custom: return "정한 템포로 계속 같은 박자를 내요."
        case .music: return "음악이 있는 영상(PMV 등)의 소리에서 박자를 찾아 빛을 음악에 맞춰요. 배속·건너뛰기에도 다시 맞춰요."
        }
    }

    private func analyze() {
        guard let m = media, engine.musicBPM == nil, !analyzing else { return }
        analyzing = true
        analyzeFailed = false
        Task {
            let r = await MusicTempoDetector.detect(url: m.url, id: m.id)
            analyzing = false
            if let r {
                engine.musicBPM = r.bpm
                engine.musicFirstBeat = r.firstBeat
            } else {
                analyzeFailed = true
            }
        }
    }
}
