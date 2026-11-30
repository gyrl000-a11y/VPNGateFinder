import SwiftUI

/// 120fps 모션 도형 + 호흡 링 + Metal 광원. 엔진의 위상 누적기를 매 프레임 읽어 그린다.
struct MotionStage: View {
    let engine: ApexSessionEngine
    /// 파트너 모드: 아주 어둡게
    var brightness: Double = 1

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0)) { _ in
            let t = engine.now()
            let phase = engine.phase
            let p = engine.accumulator.phase(at: t)
            let breath = MotionGeometryMath.breath(at: t)
            let color = phase.color
            ZStack {
                GeometryReader { g in
                    Rectangle()
                        .fill(Color.black)
                        .colorEffect(ShaderLibrary.apexAura(
                            .float2(g.size),
                            .float(Float(p.truncatingRemainder(dividingBy: 1))),
                            .float(Float(phase.usesBreathRing ? breath.scale : 0.3)),
                            .color(color),
                            .float(Float(0.9 * brightness))))
                }
                Canvas { ctx, size in
                    draw(ctx: &ctx, size: size, phase: phase, p: p, t: t, breath: breath.scale)
                }
                if phase.usesBreathRing {
                    VStack {
                        Spacer()
                        Text(verbatim: breath.label)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(color.opacity(0.75 * brightness))
                            .padding(.bottom, 10)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize, phase: ApexPhase, p: Double, t: Double, breath: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let r = min(size.width, size.height) * 0.42
        let color = phase.color.opacity(brightness)
        let g = phase.geometry

        // 궤도 (흐린 선)
        switch g {
        case .stroke, .pair, .lock, .burst, .glide:
            var track = Path()
            track.move(to: CGPoint(x: c.x, y: c.y - r * phase.amplitude))
            track.addLine(to: CGPoint(x: c.x, y: c.y + r * phase.amplitude))
            ctx.stroke(track, with: .color(color.opacity(0.18)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        case .rock:
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r * 0.28, y: c.y - r * 0.55, width: r * 0.56, height: r * 1.1)),
                       with: .color(color.opacity(0.18)), lineWidth: 4)
        case .angle:
            let tilt = sin(t * 2 * .pi / 12) * .pi / 6
            var track = Path()
            track.move(to: CGPoint(x: c.x - sin(tilt) * r, y: c.y + cos(tilt) * r))
            track.addLine(to: CGPoint(x: c.x + sin(tilt) * r, y: c.y - cos(tilt) * r))
            ctx.stroke(track, with: .color(color.opacity(0.18)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        case .grind:
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r * 0.18, y: c.y - r * 0.18, width: r * 0.36, height: r * 0.36)),
                       with: .color(color.opacity(0.2)), lineWidth: 3)
        case .still, .breath:
            break
        }

        // 호흡 링 (2단 들숨 → 7초 날숨)
        if phase.usesBreathRing {
            let br = r * (0.35 + 0.6 * breath)
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - br, y: c.y - br, width: br * 2, height: br * 2)),
                       with: .color(color.opacity(0.85)), lineWidth: 5)
        }

        // 움직이는 점
        guard g != .still && g != .breath else { return }
        let pt = MotionGeometryMath.point(g, phase: p, amplitude: phase.amplitude, time: t)
        let pos = CGPoint(x: c.x + pt.x * r, y: c.y - pt.y * r)
        let dot: CGFloat = g == .burst ? 34 + 10 * CGFloat(abs(sin(p * .pi))) : 30
        ctx.fill(Path(ellipseIn: CGRect(x: pos.x - dot / 2, y: pos.y - dot / 2, width: dot, height: dot)), with: .color(color))
        if g == .pair {
            // 두 점이 같은 박자로 (호흡 맞추기)
            let pos2 = CGPoint(x: c.x + r * 0.35, y: c.y - pt.y * r)
            let pos1 = CGPoint(x: c.x - r * 0.35, y: c.y - pt.y * r)
            for q in [pos1, pos2] {
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - 12, y: q.y - 12, width: 24, height: 24)), with: .color(color.opacity(0.6)))
            }
        }
        if g == .lock {
            // 고정 링
            let lr = r * 0.62
            var ring = Path()
            ring.addArc(center: c, radius: lr, startAngle: .degrees(t * 40), endAngle: .degrees(t * 40 + 300), clockwise: false)
            ctx.stroke(ring, with: .color(color.opacity(0.7)), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [2, 10]))
        }
    }
}

/// 화면 테두리 경고 빛 (AUTO-BRAKE · ZERO-DRIFT)
struct BezelFlashView: View {
    let flash: BezelFlash?

    var body: some View {
        GeometryReader { g in
            if let f = flash {
                Rectangle()
                    .fill(Color.black.opacity(0.001))
                    .colorEffect(ShaderLibrary.apexBezel(
                        .float2(g.size),
                        .float(f == .driftSlow ? 1 : 0),
                        .float(1),
                        .color(f == .driftSlow ? Color(hex: 0xEAB308) : AppTheme.neonCrimson)))
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.25), value: flash)
        .ignoresSafeArea()
    }
}
