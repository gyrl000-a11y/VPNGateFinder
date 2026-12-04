import AVFoundation
import CoreVideo
import Observation
import SwiftUI
import UIKit
import Vision

// MARK: - 설정

/// 세로로 볼 때 가로·정방형 영상을 9:16(세로 16)으로 채우는 설정. 보관함 플레이어·세로 피드가 같이 쓴다.
@MainActor
@Observable
final class VideoFillSettings {
    static let shared = VideoFillSettings()
    static let fillKey = "video.fill916"
    static let personKey = "video.fill916.followPerson"

    /// 켜면 세로 화면에서 9:16 틀을 채우고 양옆을 자른다 (기본 끔)
    var fill: Bool { didSet { UserDefaults.standard.set(fill, forKey: Self.fillKey) } }
    /// 켜면 잘린 위치를 사람 쪽으로 맞춘다 (1초에 한 번 작은 사람 찾기, 기본 끔)
    var followPerson: Bool { didSet { UserDefaults.standard.set(followPerson, forKey: Self.personKey) } }

    private init() {
        fill = UserDefaults.standard.bool(forKey: Self.fillKey)
        followPerson = UserDefaults.standard.bool(forKey: Self.personKey)
    }

    /// 두 손가락: 벌리면 채움, 오므리면 전체 보기. 바뀌었으면 안내 문구, 그대로면 nil
    func pinch(_ magnification: CGFloat) -> String? {
        guard let v = VideoFillMath.pinchResult(magnification), v != fill else { return nil }
        fill = v
        return v ? "9:16으로 채움" : "전체 보기"
    }
}

// MARK: - 순수 계산 (테스트 있음)

enum VideoFillMath {
    /// 목표 틀: 가로 9 : 세로 16
    static let targetAspect: CGFloat = 9.0 / 16.0
    /// 원본이 720p 이하면 이 배율까지만 키움 (더 키우면 뭉개짐)
    static let lowResZoomCap: CGFloat = 2.0

    struct Layout: Equatable {
        var videoRect: CGRect
        var zoomed: Bool
    }

    struct RGB: Equatable {
        var r: Double, g: Double, b: Double
        static let black = RGB(r: 0, g: 0, b: 0)
        func distance(_ o: RGB) -> Double { max(abs(r - o.r), abs(g - o.g), abs(b - o.b)) }
        func scaled(_ f: Double) -> RGB { RGB(r: r * f, g: g * f, b: b * f) }
    }

    /// 원본 크기(픽셀)에 따른 최대 확대 배율 (전체 보기 대비)
    static func maxZoom(for video: CGSize) -> CGFloat {
        min(video.width, video.height) <= 720.5 ? lowResZoomCap : .greatestFiniteMagnitude
    }

    /// 영상을 놓을 자리. 채우기는 세로 화면 + 9:16보다 넓은 영상일 때만.
    /// focusX: 영상 가로 중 화면 가운데에 올 지점(0~1). 양옆 끝은 화면 밖으로 빈틈이 생기지 않게 막는다.
    static func layout(container c: CGSize, video v: CGSize, fill: Bool, focusX: CGFloat = 0.5) -> Layout {
        guard c.width > 0, c.height > 0, v.width > 0, v.height > 0 else {
            return Layout(videoRect: CGRect(origin: .zero, size: c), zoomed: false)
        }
        let fit = min(c.width / v.width, c.height / v.height)
        var scale = fit
        var zoomed = false
        let portrait = c.height > c.width
        let wide = v.width / v.height > targetAspect + 0.01
        if fill && portrait && wide {
            let boxH = min(c.height, c.width / targetAspect)
            let need = max(c.width / v.width, boxH / v.height)
            let capped = min(need, fit * maxZoom(for: v))
            if capped > fit * 1.001 { scale = capped; zoomed = true }
        }
        let w = v.width * scale, h = v.height * scale
        var x = (c.width - w) / 2
        if zoomed && w > c.width {
            x = c.width / 2 - min(max(focusX, 0), 1) * w
            x = min(0, max(c.width - w, x))
        }
        return Layout(videoRect: CGRect(x: x, y: (c.height - h) / 2, width: w, height: h), zoomed: zoomed)
    }

    /// 화면에 보이는 영상 가로 범위 (0~1)
    static func visibleRange(_ l: Layout, container: CGSize) -> ClosedRange<CGFloat> {
        let r = l.videoRect
        guard r.width > 0 else { return 0...1 }
        let a = max(0, -r.minX / r.width)
        let b = min(1, (container.width - r.minX) / r.width)
        return a < b ? a...b : 0...1
    }

    /// 핀치 배율 → 채우기 켬(true)/끔(false), 애매하면 nil
    static func pinchResult(_ magnification: CGFloat) -> Bool? {
        if magnification >= 1.12 { return true }
        if magnification <= 0.9 { return false }
        return nil
    }

    /// 사람 상자들(0~1)에서 화면 가운데에 둘 가로 지점. 다 같이 보이면 전체 가운데, 아니면 제일 큰 사람.
    static func personFocus(_ boxes: [CGRect], visibleWidth: CGFloat) -> CGFloat? {
        guard let first = boxes.first else { return nil }
        let union = boxes.dropFirst().reduce(first) { $0.union($1) }
        if union.width <= visibleWidth { return union.midX }
        let largest = boxes.max { $0.width * $0.height < $1.width * $1.height } ?? first
        return largest.midX
    }

    /// 조금 움직인 건 무시 (화면이 흔들리지 않게)
    static func shouldRefocus(from: CGFloat, to: CGFloat) -> Bool { abs(from - to) > 0.06 }

    /// YCbCr(BT.709) → RGB 0~1
    static func rgb(y: Double, cb: Double, cr: Double, fullRange: Bool) -> RGB {
        let yy = fullRange ? y / 255 : (y - 16) / 219
        let u = (cb - 128) / (fullRange ? 255 : 224)
        let v = (cr - 128) / (fullRange ? 255 : 224)
        func c(_ x: Double) -> Double { min(1, max(0, x)) }
        return RGB(r: c(yy + 1.5748 * v), g: c(yy - 0.1873 * u - 0.4681 * v), b: c(yy + 1.8556 * u))
    }

    /// 영상 맨 위·맨 아래 가장자리의 평균 색 (보이는 가로 범위만, 3줄 × 24칸 = 한쪽 72점만 읽음)
    static func edgeColors(_ pb: CVPixelBuffer, xRange: ClosedRange<CGFloat>) -> (top: RGB, bottom: RGB)? {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard w > 16, h > 16 else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        let cols = 24
        let span = xRange.upperBound - xRange.lowerBound
        let xs = (0..<cols).map { i in
            min(w - 1, max(0, Int((xRange.lowerBound + span * (CGFloat(i) + 0.5) / CGFloat(cols)) * CGFloat(w - 1))))
        }
        let fr: [CGFloat] = [0.006, 0.016, 0.026]
        let topRows = fr.map { min(h - 1, Int($0 * CGFloat(h))) }
        let bottomRows = fr.map { max(0, h - 1 - Int($0 * CGFloat(h))) }

        func average(_ rows: [Int]) -> RGB? {
            var sr = 0.0, sg = 0.0, sb = 0.0, n = 0.0
            switch fmt {
            case kCVPixelFormatType_32BGRA:
                guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return nil }
                let bpr = CVPixelBufferGetBytesPerRow(pb)
                for y in rows {
                    for x in xs {
                        let p = base + y * bpr + x * 4
                        sb += Double(p[0]) / 255; sg += Double(p[1]) / 255; sr += Double(p[2]) / 255; n += 1
                    }
                }
            case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
                guard CVPixelBufferGetPlaneCount(pb) >= 2,
                      let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)?.assumingMemoryBound(to: UInt8.self),
                      let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
                let yBpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
                let cBpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
                let cW = CVPixelBufferGetWidthOfPlane(pb, 1), cH = CVPixelBufferGetHeightOfPlane(pb, 1)
                let full = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                for y in rows {
                    for x in xs {
                        let cx = min(cW - 1, x / 2), cy = min(cH - 1, y / 2)
                        let c = cBase + cy * cBpr + cx * 2
                        let px = rgb(y: Double(yBase[y * yBpr + x]), cb: Double(c[0]), cr: Double(c[1]), fullRange: full)
                        sr += px.r; sg += px.g; sb += px.b; n += 1
                    }
                }
            default:
                return nil
            }
            return n > 0 ? RGB(r: sr / n, g: sg / n, b: sb / n) : nil
        }
        guard let t = average(topRows), let b = average(bottomRows) else { return nil }
        return (t, b)
    }

    /// 사람 찾기 (Vision). 1초에 한 번, 화면에 안 보이는 뒤쪽에서만 부른다.
    static func detectPersonFocus(_ pb: CVPixelBuffer, visibleWidth: CGFloat) -> CGFloat? {
        let req = VNDetectHumanRectanglesRequest()
        req.upperBodyOnly = false
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
        do { try handler.perform([req]) } catch { return nil }
        let boxes = (req.results ?? []).filter { $0.confidence > 0.5 }.map(\.boundingBox)
        return personFocus(boxes, visibleWidth: visibleWidth)
    }
}

// MARK: - 화면

/// AVPlayerLayer로만 영상을 보여 주는 화면 (잠금 화면 '지금 재생 중'에 안 뜨게 AVPlayerViewController는 쓰지 않음).
/// fill이 켜져 있으면 세로에서 9:16으로 채우고, 남는 위아래는 영상 가장자리 색 그라데이션으로 칠한다.
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    var fill: Bool = false
    var followPerson: Bool = false

    func makeUIView(context: Context) -> FillPlayerView {
        let v = FillPlayerView()
        v.attach(player)
        v.setOptions(fill: fill, followPerson: followPerson, animated: false)
        return v
    }

    func updateUIView(_ v: FillPlayerView, context: Context) {
        if v.player !== player { v.attach(player) }
        v.setOptions(fill: fill, followPerson: followPerson, animated: true)
    }

    static func dismantleUIView(_ v: FillPlayerView, coordinator: ()) { v.detach() }
}

final class FillPlayerView: UIView {
    final class PlayerLayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class GradientView: UIView {
        override static var layerClass: AnyClass { CAGradientLayer.self }
        var gradient: CAGradientLayer { layer as! CAGradientLayer }
    }

    private let videoView = PlayerLayerView()
    private let topBand = GradientView()
    private let bottomBand = GradientView()
    private(set) var player: AVPlayer?
    var playerLayer: AVPlayerLayer { videoView.playerLayer }

    private var fill = false
    private var followPerson = false
    private var videoSize: CGSize = .zero
    private var focusX: CGFloat = 0.5
    private var current = VideoFillMath.Layout(videoRect: .zero, zoomed: false)
    private var topColor = VideoFillMath.RGB.black
    private var bottomColor = VideoFillMath.RGB.black

    private var itemObs: NSKeyValueObservation?
    private var sizeObs: NSKeyValueObservation?
    private var output: AVPlayerItemVideoOutput?
    private weak var outputItem: AVPlayerItem?
    private var sampleTask: Task<Void, Never>?
    /// 멈춰 있을 땐 같은 영상에서 한 번만 색을 뽑음
    private var sampledItem: ObjectIdentifier?
    private var tick = 0
    private var personBusy = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        videoView.playerLayer.videoGravity = .resizeAspect
        videoView.backgroundColor = .clear
        addSubview(videoView)
        for b in [topBand, bottomBand] {
            b.alpha = 0
            b.isUserInteractionEnabled = false
            addSubview(b)
        }
        videoView.isUserInteractionEnabled = false
        applyColors(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func attach(_ p: AVPlayer) {
        removeOutput()
        player = p
        videoView.playerLayer.player = p
        itemObs = p.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.itemChanged() }
        }
    }

    func detach() {
        sampleTask?.cancel()
        sampleTask = nil
        removeOutput()
        itemObs = nil
        sizeObs = nil
    }

    func setOptions(fill f: Bool, followPerson fp: Bool, animated: Bool) {
        guard f != fill || fp != followPerson else { return }
        fill = f
        followPerson = fp
        if !fp { focusX = 0.5 }
        relayout(duration: animated ? 0.3 : nil)
    }

    // MARK: 배치

    private func relayout(duration: Double?) {
        setNeedsLayout()
        guard let d = duration, window != nil else { return }
        UIView.animate(withDuration: d, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.layoutIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let l = VideoFillMath.layout(container: bounds.size, video: videoSize, fill: fill, focusX: focusX)
        current = l
        videoView.frame = videoSize == .zero ? bounds : l.videoRect
        layoutBands()
        refreshSampling()
    }

    private var bandsActive: Bool { current.zoomed && current.videoRect.minY > 1 }

    private func layoutBands() {
        guard bandsActive else {
            topBand.alpha = 0
            bottomBand.alpha = 0
            return
        }
        let r = current.videoRect
        // 영상 위아래 끝 몇 pt를 색으로 살짝 덮어 경계선이 보이지 않게
        let fade = min(28, r.height * 0.06)
        let topH = r.minY + fade
        let bottomH = bounds.height - r.maxY + fade
        topBand.frame = CGRect(x: 0, y: 0, width: bounds.width, height: topH)
        bottomBand.frame = CGRect(x: 0, y: r.maxY - fade, width: bounds.width, height: bottomH)
        topBand.gradient.locations = [0, NSNumber(value: Double(r.minY / topH)), 1]
        bottomBand.gradient.locations = [0, NSNumber(value: Double(fade / bottomH)), 1]
        topBand.alpha = 1
        bottomBand.alpha = 1
    }

    private func applyColors(animated: Bool) {
        func cg(_ c: VideoFillMath.RGB, _ a: CGFloat = 1) -> CGColor {
            UIColor(red: c.r, green: c.g, blue: c.b, alpha: a).cgColor
        }
        // 화면 끝으로 갈수록 어둡게 (OLED 검정과 자연스럽게 이어짐)
        let top: [CGColor] = [cg(topColor.scaled(0.35)), cg(topColor), cg(topColor, 0)]
        let bottom: [CGColor] = [cg(bottomColor, 0), cg(bottomColor), cg(bottomColor.scaled(0.35))]
        for (view, colors) in [(topBand, top), (bottomBand, bottom)] {
            let g = view.gradient
            if animated {
                let a = CABasicAnimation(keyPath: "colors")
                a.fromValue = g.presentation()?.colors ?? g.colors
                a.toValue = colors
                a.duration = 1.0
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                g.add(a, forKey: "colors")
            }
            g.colors = colors
        }
    }

    // MARK: 영상 바뀜

    private func itemChanged() {
        removeOutput()
        sampledItem = nil
        focusX = 0.5
        let item = player?.currentItem
        sizeObs = item?.observe(\.presentationSize, options: [.initial, .new]) { [weak self] it, _ in
            let s = it.presentationSize
            Task { @MainActor in self?.sizeChanged(s) }
        }
        if item == nil { sizeChanged(.zero) }
        setNeedsLayout()
    }

    private func sizeChanged(_ s: CGSize) {
        guard s != videoSize else { return }
        videoSize = s
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshSampling()
    }

    // MARK: 가장자리 색·사람 찾기 (채울 때만, 0.5초에 한 번)

    private func refreshSampling() {
        let want = current.zoomed && window != nil && player?.currentItem != nil
        if want {
            ensureOutput()
            if sampleTask == nil {
                sampleTask = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        guard self?.sampleOnce() != nil else { return }
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
            }
        } else {
            sampleTask?.cancel()
            sampleTask = nil
            removeOutput()
        }
    }

    private func ensureOutput() {
        guard let item = player?.currentItem else { return }
        if output != nil, outputItem === item { return }
        removeOutput()
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: [
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelFormatType_32BGRA,
            ],
        ])
        item.add(out)
        output = out
        outputItem = item
        sampledItem = nil
    }

    private func removeOutput() {
        if let o = output, let i = outputItem { i.remove(o) }
        output = nil
        outputItem = nil
    }

    private func sampleOnce() {
        guard let out = output, let item = outputItem, let p = player, item === p.currentItem else { return }
        let id = ObjectIdentifier(item)
        let playing = p.timeControlStatus == .playing
        if !playing && sampledItem == id { return }
        let t = item.currentTime()
        guard out.hasNewPixelBuffer(forItemTime: t),
              let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return }
        sampledItem = id
        // 회전 정보로 돌려 보여 주는 영상은 화면과 방향이 달라 건너뜀
        let bw = CVPixelBufferGetWidth(pb), bh = CVPixelBufferGetHeight(pb)
        guard (bw >= bh) == (videoSize.width >= videoSize.height) else { return }

        let range = VideoFillMath.visibleRange(current, container: bounds.size)
        if bandsActive, let c = VideoFillMath.edgeColors(pb, xRange: range),
           c.top.distance(topColor) > 0.02 || c.bottom.distance(bottomColor) > 0.02 {
            topColor = c.top
            bottomColor = c.bottom
            applyColors(animated: true)
        }

        tick += 1
        guard followPerson, tick % 2 == 0, !personBusy, current.videoRect.width > bounds.width + 1 else { return }
        personBusy = true
        let visible = range.upperBound - range.lowerBound
        nonisolated(unsafe) let buf = pb
        Task.detached(priority: .utility) { [weak self] in
            let f = VideoFillMath.detectPersonFocus(buf, visibleWidth: visible)
            await self?.personDone(f)
        }
    }

    private func personDone(_ f: CGFloat?) {
        personBusy = false
        guard followPerson, fill, let f, VideoFillMath.shouldRefocus(from: focusX, to: f) else { return }
        focusX = f
        relayout(duration: 0.8)
    }
}
