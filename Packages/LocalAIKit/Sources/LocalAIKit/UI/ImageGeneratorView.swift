import SwiftData
import SwiftUI

/// 로컬 이미지 생성: 프롬프트 · 해상도 · 스텝 · CFG · 시드 → 보관함 직행
struct ImageGeneratorView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var phase
    @Query private var models: [InstalledAIModel]
    @State private var engine = LocalDiffusionEngine()
    @State private var s = DiffusionSettings()
    @State private var seedText = ""
    @State private var fixedSeed = false
    @State private var loaded = false

    let prompt: String

    static let sizes: [(Int, Int)] = [(512, 512), (512, 768), (768, 512), (1024, 1024)]
    static let tags = ["film photo", "35mm", "soft light", "golden hour", "portrait", "cinematic",
                       "shallow depth of field", "high detail", "night", "rain"]

    var model: InstalledAIModel? { models.first { $0.modelKind.isDiffusion && $0.isActive } }

    var body: some View {
        Form {
            if let img = engine.lastImage {
                Section {
                    Image(decorative: img, scale: 1).resizable().scaledToFit()
                        .clipShape(.rect(cornerRadius: 12))
                        .listRowInsets(EdgeInsets())
                } footer: {
                    if engine.lastItem != nil { Text("보관함에 저장했어요. 사진 앱에는 저장하지 않아요.") }
                }
            }
            Section("프롬프트") {
                TextField("장면을 영어로 적어 주세요", text: $s.prompt, axis: .vertical).lineLimit(2...6)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(Self.tags, id: \.self) { t in
                            Button(t) { s.prompt += (s.prompt.isEmpty ? "" : ", ") + t }
                                .buttonStyle(.bordered)
                                .font(.footnote)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            Section("제외할 것") {
                TextField("부정 프롬프트", text: $s.negativePrompt, axis: .vertical).lineLimit(1...4)
            }
            Section("설정") {
                Picker("해상도", selection: Binding(get: { "\(s.width)x\(s.height)" }, set: { v in
                    let p = v.split(separator: "x").compactMap { Int($0) }
                    if p.count == 2 { s.width = p[0]; s.height = p[1] }
                })) {
                    ForEach(Self.sizes.map { "\($0.0)x\($0.1)" }, id: \.self) { Text($0.replacingOccurrences(of: "x", with: " × ")).tag($0) }
                }
                Stepper("스텝 \(s.steps)", value: $s.steps, in: 1...50)
                VStack(alignment: .leading) {
                    LabeledContent("CFG") { Text(s.cfgWeight, format: .number.precision(.fractionLength(1))).monospacedDigit() }
                    Slider(value: $s.cfgWeight, in: 0...15, step: 0.5)
                }
                Toggle("시드 고정", isOn: $fixedSeed)
                if fixedSeed {
                    HStack {
                        TextField("시드", text: $seedText).keyboardType(.numberPad)
                        Button("무작위") { seedText = String(UInt32.random(in: 0...UInt32.max)) }
                    }
                }
            }
            if let m = model {
                Section {
                    LabeledContent("모델", value: m.name)
                } footer: {
                    Text(m.modelKind == .sdxlTurbo
                         ? "SDXL Turbo는 1~4 스텝, CFG 0이 맞아요."
                         : "SD 1.5는 15~25 스텝, CFG 6~8이 무난해요. 1024는 메모리가 부족할 수 있어요.")
                }
            }
            if let e = engine.error {
                Section { Text(e).foregroundStyle(.red) }
            }
        }
        .navigationTitle("이미지 만들기")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 8) {
                if engine.running {
                    ProgressView(value: engine.progress) {
                        Text("\(engine.step)/\(engine.totalSteps) 스텝").font(.footnote)
                    }
                }
                Button {
                    if engine.running { engine.cancel() } else { start() }
                } label: {
                    Text(engine.running ? "중지" : "생성").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model == nil || (!engine.running && s.prompt.isEmpty))
            }
            .padding()
        }
        .toolbar {
            if OnDeviceModelSession.shared.showMemoryBadge {
                ToolbarItem(placement: .topBarTrailing) { MemoryBadge() }
            }
        }
        .onAppear {
            guard !loaded, let m = model else { return }
            loaded = true
            s = DiffusionSettings.defaults(for: m.modelKind)
            s.prompt = prompt
        }
        .onDisappear {
            engine.cancel()
            OnDeviceModelSession.shared.unloadAll()
        }
        .onChange(of: phase) { _, p in if p == .background { engine.cancel() } }
    }

    func start() {
        guard let m = model else { return }
        s.seed = fixedSeed ? UInt64(seedText) : nil
        engine.generate(model: m, settings: s, context: ctx)
    }
}
