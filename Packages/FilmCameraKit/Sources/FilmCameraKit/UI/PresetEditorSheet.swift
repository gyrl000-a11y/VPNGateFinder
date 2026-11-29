import SwiftUI

/// 커스텀 필름 프리셋 에디터 (기본 필름을 바탕으로 새로 만들거나 내 필름을 고침)
struct PresetEditorSheet: View {
    let c: FilmCameraController
    @State private var p: FilmPreset
    @Environment(\.dismiss) private var dismiss
    private let isCustom: Bool

    init(c: FilmCameraController, base: FilmPreset) {
        self.c = c
        let custom = c.customPresets.contains { $0.id == base.id }
        isCustom = custom
        var start = base
        if !custom {
            start = FilmPreset(name: base.name + " 내 버전", look: base.look, lutStrength: base.lutStrength,
                               virtualISO: base.virtualISO, dynamicRange: base.dynamicRange,
                               preferredAperture: base.preferredAperture, exposureBias: base.exposureBias,
                               contrast: base.contrast, shadowFade: base.shadowFade, saturation: base.saturation,
                               temperatureShift: base.temperatureShift, tintShift: base.tintShift,
                               grainAmount: base.grainAmount, grainSize: base.grainSize,
                               halationAmount: base.halationAmount, bloomAmount: base.bloomAmount,
                               vignetteAmount: base.vignetteAmount)
        }
        _p = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("이름", text: $p.name)
                    Picker("기본 룩", selection: Binding(get: { p.look }, set: { p.baseLUTName = $0.rawValue })) {
                        ForEach(FilmLook.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("가상 ISO", selection: $p.virtualISO) {
                        ForEach([100, 160, 200, 400, 800, 1600, 3200], id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker("다이내믹 레인지", selection: $p.dynamicRange) {
                        ForEach(DRLevel.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("추천 조리개", selection: $p.preferredAperture) {
                        ForEach(ApertureStop.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section("톤") {
                    slider("노출", $p.exposureBias, -2...2)
                    slider("대비", $p.contrast, 0...1)
                    slider("섀도 페이드", $p.shadowFade, 0...0.3)
                    slider("채도", $p.saturation, 0...1.6)
                    slider("색온도", $p.temperatureShift, -1...1)
                    slider("색조", $p.tintShift, -1...1)
                    slider("룩 강도", $p.lutStrength, 0...1)
                }
                Section("필름 질감") {
                    slider("그레인 양", $p.grainAmount, 0...1)
                    slider("그레인 크기", $p.grainSize, 0.5...3)
                    slider("할레이션", $p.halationAmount, 0...1)
                    slider("블룸", $p.bloomAmount, 0...1)
                    slider("비네팅", $p.vignetteAmount, 0...1)
                }
            }
            .navigationTitle(isCustom ? "필름 편집" : "새 필름")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        let saved = p
                        Task { await c.saveCustom(saved) }
                        dismiss()
                    }
                    .disabled(p.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.large])
    }

    private func slider(_ title: String, _ v: Binding<Float>, _ range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", v.wrappedValue)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: v, in: range)
        }
    }
}
