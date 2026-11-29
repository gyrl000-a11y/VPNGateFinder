import SwiftData
import SwiftUI

/// 시나리오 · 롤플레이 프리셋 편집
struct ScenarioPresetEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var ctx
    @Bindable var preset: ScenarioPreset

    private let styles = ["반말", "존댓말", "구어체", "문어체"]

    var body: some View {
        Form {
            Section {
                TextField("이름", text: $preset.title)
            }
            Section {
                TextField("세계관 · 상황", text: $preset.systemPrompt, axis: .vertical).lineLimit(3...10)
            } header: { Text("시스템 프롬프트") }
            Section("캐릭터 페르소나") {
                TextField("이름, 성격, 관계, 말버릇", text: $preset.persona, axis: .vertical).lineLimit(3...10)
            }
            Section {
                TextField("말투", text: $preset.speechStyle)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(styles, id: \.self) { s in
                            Button(s) { preset.speechStyle = s }
                                .buttonStyle(.bordered)
                                .tint(preset.speechStyle == s ? .accentColor : .secondary)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            } header: { Text("말투") }
            Section {
                TextField("사용자: …\n캐릭터: …", text: $preset.fewShotExamples, axis: .vertical).lineLimit(4...12)
            } header: { Text("대화 예시") } footer: { Text("2~3턴 정도 적어 두면 말투가 잘 잡혀요.") }
            Section {
                Toggle("한국어로만 답하기", isOn: $preset.forceKorean)
                Toggle("생각 모드 (Qwen3)", isOn: $preset.thinking)
            } footer: {
                Text("생각 모드를 켜면 답하기 전에 추론을 해서 첫 글자가 늦게 나와요. 롤플레이는 꺼 두는 게 좋아요.")
            }
            Section("생성 설정") {
                slider("온도", value: $preset.temperature, range: 0...1.5, step: 0.05)
                slider("Top-p", value: $preset.topP, range: 0.1...1, step: 0.05)
                slider("반복 억제", value: $preset.repetitionPenalty, range: 1...1.5, step: 0.01)
                Stepper("최대 토큰 \(preset.maxTokens)", value: $preset.maxTokens, in: 64...2048, step: 64)
            }
        }
        .navigationTitle(preset.title.isEmpty ? "새 프리셋" : preset.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("완료") {
                    preset.updatedAt = Date()
                    if preset.title.isEmpty { preset.title = "프리셋" }
                    try? ctx.save()
                    dismiss()
                }
            }
        }
    }

    func slider(_ title: String, value: Binding<Float>, range: ClosedRange<Float>, step: Float) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title) { Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit() }
            Slider(value: value, in: range, step: step)
        }
    }
}
