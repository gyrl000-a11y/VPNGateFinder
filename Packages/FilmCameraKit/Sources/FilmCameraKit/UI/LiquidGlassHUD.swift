import SwiftUI
import UIKit

/// 필름 카메라 화면: 뷰파인더 위에 떠 있는 리퀴드 글래스 HUD
/// 상단 바 · 조리개/초점거리 필 · 하단 데크를 각각 GlassEffectContainer 한 평면에 둬서 유리가 겹치지 않게 한다.
struct FilmCameraScreen: View {
    @Bindable var c: FilmCameraController
    var onClose: () -> Void
    @Namespace private var glass
    @State private var apertureOpen = false
    @State private var showDial = false
    @State private var showEditor = false
    @State private var focusPoint: CGPoint?

    private var angle: Angle { .degrees(c.orientation.tilt.iconAngle) }
    private let spin = Animation.spring(duration: 0.28, bounce: 0.15)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            viewfinder
            VStack(spacing: 14) {
                if !c.clean { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
                Spacer()
                if !c.clean { lensPills.transition(.opacity) }
                deck
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            if let m = c.message { toast(m) }
        }
        .animation(.snappy, value: c.clean)
        .animation(spin, value: c.orientation.tilt)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showDial) { FilmDialSheet(c: c, edit: { showDial = false; showEditor = true }) }
        .sheet(isPresented: $showEditor) { PresetEditorSheet(c: c, base: c.preset) }
    }

    // MARK: 뷰파인더 (4:3, 탭 = 깨끗한 화면, 두 번 탭 = 초점·노출)

    private var viewfinder: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = w * 4 / 3
            ZStack {
                if let p = c.pipeline {
                    ProMotionViewfinder(pipeline: p, frames: c.session.frames, preset: c.preset)
                }
                if c.grid { GridOverlay() }
                if let f = focusPoint {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 70, height: 70).position(x: f.x * w, y: f.y * h)
                        .transition(.opacity)
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2).onEnded { v in
                let p = CGPoint(x: v.location.x / w, y: v.location.y / h)
                focusPoint = p
                c.session.focus(at: p)
                Task { try? await Task.sleep(for: .seconds(1.2)); focusPoint = nil }
            })
            .onTapGesture { c.clean.toggle() }
            .position(x: w / 2, y: geo.size.height / 2 - 20)
        }
    }

    // MARK: 상단 플로팅 바

    private var topBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    iconButton("xmark", "닫기") { onClose() }
                    iconButton(c.flash ? "bolt.fill" : "bolt.slash", c.flash ? "플래시 켬" : "플래시 끔",
                               tint: c.flash ? .yellow : nil) { c.flash.toggle() }
                    iconButton(c.state.whiteBalanceLocked ? "lock.fill" : "circle.lefthalf.filled", "화이트밸런스 고정",
                               label: "WB", tint: c.state.whiteBalanceLocked ? .orange : nil) { c.session.toggleWhiteBalanceLock() }
                    Text(c.preset.dynamicRange.label).font(.caption.weight(.bold).monospaced())
                        .rotationEffect(angle).frame(width: 52, height: 44)
                    Menu {
                        Toggle("3분할 격자", isOn: $c.grid)
                        Picker("다중 노출", selection: $c.doubleExposureMode) {
                            Text("끔").tag(Int?.none)
                            ForEach(Array(["반반", "스크린", "곱하기", "밝게", "어둡게", "오버레이", "더하기"].enumerated()), id: \.offset) { i, n in
                                Text(n).tag(Int?.some(i))
                            }
                        }
                        Picker("회오리 보케", selection: $c.swirl) {
                            Text("끔").tag(Float(0))
                            Text("약하게").tag(Float(0.5))
                            Text("강하게").tag(Float(1))
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3").rotationEffect(angle).frame(width: 44, height: 44)
                    }
                }
                .padding(.horizontal, 4)
                .glassEffect(.regular.interactive(), in: .capsule)
                Spacer(minLength: 0)
                Text(megapixels).font(.caption.weight(.heavy).monospaced())
                    .rotationEffect(angle)
                    .frame(width: 58, height: 44)
                    .glassEffect(.regular, in: .capsule)
            }
            .foregroundStyle(.white)
        }
    }

    private var megapixels: String {
        let mp = Double(c.state.photoWidth) * Double(c.state.photoHeight) / 1_000_000
        return mp > 0 ? "\(Int(mp.rounded()))M" : "RAW"
    }

    // MARK: 조리개(유체 확장) + 초점거리 필

    private var lensPills: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if apertureOpen {
                    ForEach(ApertureStop.allCases) { s in
                        Button {
                            c.setAperture(s)
                            withAnimation(.snappy) { apertureOpen = false }
                        } label: {
                            Text(s.shortLabel).font(.caption.weight(.bold).monospacedDigit())
                                .rotationEffect(angle)
                                .frame(minWidth: 40, minHeight: 40)
                        }
                        .glassEffect(s == c.state.aperture ? .regular.tint(.yellow.opacity(0.5)).interactive() : .regular.interactive(),
                                     in: .capsule)
                        .glassEffectID("ap-\(s.rawValue)", in: glass)
                    }
                } else {
                    Button {
                        withAnimation(.snappy) { apertureOpen = true }
                        c.apertureClick()
                    } label: {
                        Text(c.state.aperture == .auto ? apertureAutoLabel : c.state.aperture.label)
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .rotationEffect(angle)
                            .padding(.horizontal, 14).frame(height: 40)
                    }
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("ap-\(c.state.aperture.rawValue)", in: glass)
                    .disabled(!c.state.focal.supportsAperture)
                    .opacity(c.state.focal.supportsAperture ? 1 : 0.4)

                    HStack(spacing: 0) {
                        ForEach(FocalLength.allCases) { f in
                            Button { c.setFocal(f) } label: {
                                Text(f == c.state.focal ? f.zoomLabel : f.zoomLabel.replacingOccurrences(of: "x", with: ""))
                                    .font(.caption.weight(f == c.state.focal ? .heavy : .medium).monospacedDigit())
                                    .foregroundStyle(f == c.state.focal ? Color.yellow : .white)
                                    .rotationEffect(angle)
                                    .frame(minWidth: 38, minHeight: 40)
                            }
                            .accessibilityLabel("\(f.rawValue)mm")
                        }
                    }
                    .padding(.horizontal, 4)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
            .foregroundStyle(.white)
        }
    }

    private var apertureAutoLabel: String {
        c.state.currentFNumber > 0 ? String(format: "ƒ/%.2g", c.state.currentFNumber) : "ƒ Auto"
    }

    // MARK: 하단 데크: 필름 배지 · 유리 링 셔터 · 최근 사진

    private var deck: some View {
        GlassEffectContainer(spacing: 10) {
            HStack {
                Button { showDial = true } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "film").font(.system(size: 16, weight: .semibold))
                        Text(c.preset.badge).font(.caption2.weight(.heavy).monospaced())
                    }
                    .rotationEffect(angle)
                    .frame(width: 64, height: 64)
                }
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
                .accessibilityLabel("필름 \(c.preset.name)")

                Spacer()

                Button { Task { await c.shoot() } } label: {
                    ZStack {
                        Circle().fill(.white).frame(width: 62, height: 62)
                        if c.developing > 0 {
                            ProgressView().tint(.black)
                        }
                        if c.waitingSecondExposure {
                            Image(systemName: "square.on.square").foregroundStyle(.black).rotationEffect(angle)
                        }
                    }
                    .frame(width: 84, height: 84)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .disabled(!c.canShoot)
                .accessibilityLabel("셔터")

                Spacer()

                Button {
                    if let u = URL(string: "photos-redirect://") { UIApplication.shared.open(u) }
                } label: {
                    Group {
                        if let t = c.lastThumbnail {
                            Image(uiImage: t).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo.stack").font(.system(size: 20))
                        }
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .rotationEffect(angle)
                    .frame(width: 64, height: 64)
                }
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
                .accessibilityLabel("최근 사진")
            }
            .foregroundStyle(.white)
        }
    }

    private func iconButton(_ icon: String, _ a11y: String, label: String? = nil, tint: Color? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let label { Text(label).font(.caption.weight(.bold)) } else { Image(systemName: icon) }
            }
            .foregroundStyle(tint ?? .white)
            .rotationEffect(angle)
            .frame(width: 44, height: 44)
        }
        .accessibilityLabel(a11y)
    }

    private func toast(_ m: String) -> some View {
        Text(m).font(.footnote.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .rotationEffect(angle)
            .task(id: m) {
                try? await Task.sleep(for: .seconds(2.5))
                if c.message == m { c.message = nil }
            }
    }
}

private struct GridOverlay: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            for i in 1...2 {
                let x = size.width * CGFloat(i) / 3, y = size.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            }
            ctx.stroke(p, with: .color(.white.opacity(0.28)), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }
}

/// 필름(프리셋) 고르기
struct FilmDialSheet: View {
    @Bindable var c: FilmCameraController
    var edit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("기본 필름") {
                    ForEach(FilmPreset.builtIns) { p in row(p) }
                }
                if !c.customPresets.isEmpty {
                    Section("내 필름") {
                        ForEach(c.customPresets) { p in row(p) }
                            .onDelete { idx in
                                let list = c.customPresets
                                Task { for i in idx { await c.deleteCustom(list[i]) } }
                            }
                    }
                }
            }
            .navigationTitle("필름")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("편집") { edit() } }
                ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ p: FilmPreset) -> some View {
        Button {
            c.select(p)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).foregroundStyle(.primary)
                    Text("ISO \(p.virtualISO) · \(p.dynamicRange.label)" + (p.preferredAperture == .auto ? "" : " · \(p.preferredAperture.label)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if p.id == c.presetID { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
    }
}
