import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 개인 탭 → 로컬 AI. 모든 처리는 기기 안에서만 (모델을 받을 때만 네트워크)
public struct LocalAIHubView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \InstalledAIModel.createdAt) private var models: [InstalledAIModel]
    @Query(sort: \ScenarioPreset.updatedAt, order: .reverse) private var presets: [ScenarioPreset]
    @Query(sort: \LocalChatSession.updatedAt, order: .reverse) private var sessions: [LocalChatSession]
    @Query private var images: [GeneratedImageItem]
    @State private var chat: ChatRoute?
    @State private var editing: ScenarioPreset?
    private let mem = OnDeviceModelSession.shared

    public init() {}

    struct ChatRoute: Identifiable, Hashable {
        let id = UUID()
        let session: LocalChatSession?
        let preset: ScenarioPreset?
        let ephemeral: Bool
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    var activeLLM: InstalledAIModel? { models.first { $0.modelKind == .llm && $0.isActive } }
    var activeDiffusion: InstalledAIModel? { models.first { $0.modelKind.isDiffusion && $0.isActive } }

    public var body: some View {
        List {
            Section {
                NavigationLink { ModelManagerView() } label: {
                    LabeledContent("모델") {
                        Text(models.isEmpty ? "없음" : "\(models.count)개")
                    }
                }
            } footer: {
                if models.isEmpty {
                    Text("파일 앱에서 MLX 모델 폴더를 가져오거나, 모델 화면에서 Hugging Face 저장소 이름으로 한 번만 내려받아요. 이후에는 인터넷 없이 돌아가요.")
                }
            }

            Section("대화") {
                Button {
                    chat = ChatRoute(session: nil, preset: nil, ephemeral: true)
                } label: {
                    Label("휘발성 대화 시작", systemImage: "eye.slash")
                }
                .disabled(activeLLM == nil)
                ForEach(presets) { p in
                    Button {
                        chat = ChatRoute(session: newSession(p), preset: p, ephemeral: false)
                    } label: {
                        Label(p.title.isEmpty ? "이름 없는 프리셋" : p.title, systemImage: "theatermasks")
                    }
                    .disabled(activeLLM == nil)
                    .swipeActions {
                        Button("편집") { editing = p }.tint(.blue)
                        Button("삭제", role: .destructive) { ctx.delete(p); try? ctx.save() }
                    }
                }
                Button {
                    let p = ScenarioPreset(title: "")
                    ctx.insert(p)
                    editing = p
                } label: {
                    Label("프리셋 만들기", systemImage: "plus")
                }
            }

            if !sessions.isEmpty {
                Section("지난 대화") {
                    ForEach(sessions.prefix(30)) { s in
                        Button {
                            chat = ChatRoute(session: s, preset: presets.first { $0.id == s.presetID }, ephemeral: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title.isEmpty ? "새 대화" : s.title).foregroundStyle(.primary).lineLimit(1)
                                Text(s.updatedAt, format: .relative(presentation: .named))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(activeLLM == nil)
                    }
                    .onDelete { idx in
                        for i in idx { deleteSession(sessions[i]) }
                    }
                }
            }

            Section("이미지") {
                NavigationLink { ImageGeneratorView(prompt: "") } label: {
                    Label("이미지 만들기", systemImage: "photo.badge.plus")
                }
                .disabled(activeDiffusion == nil)
                NavigationLink { GeneratedGalleryView() } label: {
                    LabeledContent { Text("\(images.count)") } label: {
                        Label("생성한 이미지", systemImage: "square.grid.2x2")
                    }
                }
            }
        }
        .navigationTitle("로컬 AI")
        .toolbar {
            if mem.showMemoryBadge {
                ToolbarItem(placement: .topBarTrailing) { MemoryBadge() }
            }
        }
        .navigationDestination(item: $chat) { r in
            if let m = activeLLM {
                LocalChatView(model: m, preset: r.preset, session: r.session, ephemeral: r.ephemeral)
            }
        }
        .sheet(item: $editing) { p in
            NavigationStack { ScenarioPresetEditorView(preset: p) }
        }
    }

    func newSession(_ p: ScenarioPreset) -> LocalChatSession {
        let s = LocalChatSession(title: "", presetID: p.id)
        ctx.insert(s)
        try? ctx.save()
        return s
    }

    func deleteSession(_ s: LocalChatSession) {
        let sid = s.id
        try? ctx.delete(model: LocalChatMessage.self, where: #Predicate { $0.sessionID == sid })
        ctx.delete(s)
        try? ctx.save()
    }
}

/// 앱 메모리 칩 (phys_footprint / 남은 한도)
public struct MemoryBadge: View {
    public init() {}
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let used = OnDeviceModelSession.footprintBytes()
            let free = OnDeviceModelSession.availableBytes()
            Text("\(Self.gb(used)) · 남음 \(Self.gb(free))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(free < 800_000_000 ? .red : .secondary)
        }
        .accessibilityLabel("메모리 사용량")
    }

    static func gb(_ b: UInt64) -> String { String(format: "%.1fGB", Double(b) / 1_073_741_824) }
}

/// 모델 가져오기 · 활성 전환 · 삭제 · 1회 다운로드
struct ModelManagerView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \InstalledAIModel.createdAt) private var models: [InstalledAIModel]
    @State private var importing = false
    @State private var busy: String?
    @State private var progress: Double = 0
    @State private var repo = ""
    @State private var error: String?
    @Bindable private var mem = OnDeviceModelSession.shared

    var body: some View {
        List {
            ForEach([InstalledAIModel.Kind.llm, .sd15], id: \.self) { group in
                let list = models.filter { group == .llm ? $0.modelKind == .llm : $0.modelKind.isDiffusion }
                Section(group == .llm ? "언어 모델" : "이미지 모델") {
                    if list.isEmpty {
                        Text("없음").foregroundStyle(.secondary)
                    }
                    ForEach(list) { m in
                        Button { ModelRegistryManager.activate(m, context: ctx) } label: {
                            HStack {
                                Image(systemName: m.isActive ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(m.isActive ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.name).foregroundStyle(.primary).lineLimit(1)
                                    Text("\(m.modelKind.title) · \(ByteCountFormatter.string(fromByteCount: m.sizeBytes, countStyle: .file))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions {
                            Button("삭제", role: .destructive) { ModelRegistryManager.delete(m, context: ctx) }
                        }
                    }
                }
            }

            Section {
                Button { importing = true } label: { Label("파일 앱에서 폴더 가져오기", systemImage: "folder.badge.plus") }
                    .disabled(busy != nil)
            } footer: {
                Text("언어 모델: config.json · tokenizer.json · *.safetensors가 든 MLX 4-bit 폴더. 이미지 모델: unet · vae · text_encoder 폴더가 있는 diffusers 형식 (SD 1.5, SDXL Turbo).")
            }

            Section {
                TextField("mlx-community/Qwen3-4B-4bit", text: $repo)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("한 번 내려받기") { download() }
                    .disabled(busy != nil || repo.split(separator: "/").count != 2)
            } header: {
                Text("Hugging Face에서 받기")
            } footer: {
                Text("받는 동안만 인터넷을 써요. 몇 GB라 Wi-Fi에서 받아 주세요.")
            }

            if let busy {
                Section {
                    ProgressView(value: progress) { Text(busy).lineLimit(1) }
                }
            }

            Section {
                Toggle("메모리 표시", isOn: $mem.showMemoryBadge)
            } footer: {
                Text("언어 모델, 이미지 모델, 필름 카메라는 동시에 메모리에 올리지 않아요. 하나를 쓰면 나머지는 자동으로 내려요.")
            }
        }
        .navigationTitle("모델")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { r in
            guard case .success(let url) = r else { return }
            busy = "복사 중: \(url.lastPathComponent)"
            progress = 0
            Task {
                do { _ = try await ModelRegistryManager.importFolder(url, context: ctx) } catch { self.error = error.localizedDescription }
                busy = nil
            }
        }
        .alert("모델", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("확인", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    func download() {
        let r = repo
        busy = "목록 확인 중"
        progress = 0
        Task {
            do {
                _ = try await ModelRegistryManager.download(repo: r, context: ctx) { p, f in
                    progress = p
                    busy = f
                }
                repo = ""
            } catch {
                self.error = error.localizedDescription
            }
            busy = nil
        }
    }
}
