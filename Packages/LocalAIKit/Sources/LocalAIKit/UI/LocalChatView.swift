import SwiftData
import SwiftUI

/// 오프라인 채팅: 스트리밍 · 중지 · 다시 생성 · 직접 수정 · 되돌리기 · 휘발성 모드 · 장면 이미지
struct LocalChatView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var phase
    @State private var chat: LocalChatModel?
    @State private var input = ""
    @State private var editingLine: ChatLine?
    @State private var editText = ""
    @State private var scene: SceneToImageCoordinator.Draft?
    @State private var sceneBusy = false
    @Query private var models: [InstalledAIModel]
    @FocusState private var focused: Bool

    let model: InstalledAIModel
    let preset: ScenarioPreset?
    let session: LocalChatSession?
    let ephemeral: Bool

    var body: some View {
        Group {
            if let chat {
                content(chat)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(preset?.title.isEmpty == false ? preset!.title : (ephemeral ? "휘발성 대화" : "대화"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if chat == nil {
                chat = LocalChatModel(model: model, preset: preset, session: session, ephemeral: ephemeral, context: ctx)
            }
        }
        .onDisappear {
            chat?.discardIfEphemeral()
            OnDeviceModelSession.shared.unloadAll()
        }
        .onChange(of: phase) { _, p in
            if p == .background { chat?.stop(); OnDeviceModelSession.shared.unloadAll() }
        }
    }

    @ViewBuilder
    func content(_ chat: LocalChatModel) -> some View {
        ScrollViewReader { proxy in
            List {
                if chat.ephemeral {
                    Section {
                        Label("이 대화는 저장되지 않아요. 화면을 나가면 지워져요.", systemImage: "eye.slash")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                ForEach(chat.lines) { line in
                    MessageRow(line: line, streaming: chat.streaming && line.id == chat.lines.last?.id)
                        .id(line.id)
                        .listRowSeparator(.hidden)
                        .contextMenu { menu(chat, line) }
                }
                if let e = chat.error {
                    Text(e).font(.footnote).foregroundStyle(.red)
                }
            }
            .listStyle(.plain)
            .onChange(of: chat.lines.last?.content) {
                if let id = chat.lines.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        .safeAreaBar(edge: .bottom) { inputBar(chat) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("다시 생성", systemImage: "arrow.clockwise") { chat.regenerate() }
                        .disabled(chat.streaming || chat.lines.last?.role != "assistant")
                    Button("이전 턴으로 되돌리기", systemImage: "arrow.uturn.backward") { chat.undoTurn() }
                        .disabled(chat.streaming || chat.lines.isEmpty)
                    if let last = chat.lines.last(where: { $0.role == "assistant" }) {
                        Button("이 장면 이미지 만들기", systemImage: "photo") { makeScene(chat, last) }
                            .disabled(chat.streaming || sceneBusy || activeDiffusion == nil)
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
            if OnDeviceModelSession.shared.showMemoryBadge {
                ToolbarItem(placement: .topBarLeading) { MemoryBadge() }
            }
        }
        .alert("응답 고치기", isPresented: Binding(get: { editingLine != nil }, set: { if !$0 { editingLine = nil } })) {
            TextField("내용", text: $editText, axis: .vertical)
            Button("저장") { if let l = editingLine { chat.edit(l, to: editText) } }
            Button("취소", role: .cancel) {}
        }
        .sheet(item: $scene) { d in
            NavigationStack {
                SceneDraftSheet(draft: d) { prompt in
                    scene = nil
                    if let m = activeDiffusion {
                        SceneToImageCoordinator.shared.generate(prompt: prompt, model: m, line: d.line, chat: chat, context: ctx)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .overlay(alignment: .top) {
            let c = SceneToImageCoordinator.shared
            if c.engine.running {
                ProgressView(value: c.engine.progress) {
                    Text("장면 이미지 만드는 중 \(c.engine.step)/\(c.engine.totalSteps)")
                        .font(.footnote)
                }
                .padding(12)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .padding(.horizontal)
            }
        }
    }

    var activeDiffusion: InstalledAIModel? { models.first { $0.modelKind.isDiffusion && $0.isActive } }

    @ViewBuilder
    func menu(_ chat: LocalChatModel, _ line: ChatLine) -> some View {
        Button("복사", systemImage: "doc.on.doc") { UIPasteboard.general.string = line.content }
        if line.role == "assistant", !chat.streaming {
            Button("직접 수정", systemImage: "pencil") {
                editText = line.content
                editingLine = line
            }
            if line.id == chat.lines.last?.id {
                Button("다시 생성", systemImage: "arrow.clockwise") { chat.regenerate() }
            }
            Button("이 장면 이미지 만들기", systemImage: "photo") { makeScene(chat, line) }
                .disabled(sceneBusy || activeDiffusion == nil)
        }
    }

    func makeScene(_ chat: LocalChatModel, _ line: ChatLine) {
        sceneBusy = true
        Task {
            defer { sceneBusy = false }
            do {
                let p = try await chat.scenePrompt(for: line)
                scene = .init(line: line, prompt: p)
            } catch {
                chat.error = error.localizedDescription
            }
        }
    }

    func inputBar(_ chat: LocalChatModel) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("메시지", text: $input, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
            if chat.streaming {
                Button { chat.stop() } label: { Image(systemName: "stop.fill").frame(width: 22, height: 22) }
                    .buttonStyle(.glassProminent)
                    .accessibilityLabel("생성 중지")
            } else {
                Button {
                    chat.send(input)
                    input = ""
                } label: { Image(systemName: "arrow.up").frame(width: 22, height: 22) }
                    .buttonStyle(.glassProminent)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("보내기")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

struct MessageRow: View {
    let line: ChatLine
    let streaming: Bool

    var body: some View {
        VStack(alignment: line.role == "user" ? .trailing : .leading, spacing: 6) {
            Group {
                if line.content.isEmpty && streaming {
                    ProgressView()
                } else {
                    Text(line.content).textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(line.role == "user" ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground),
                        in: .rect(cornerRadius: 18))
            if let f = line.imageFileName,
               let img = UIImage(contentsOfFile: AIPaths.generated.appendingPathComponent(f).path) {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: 260)
                    .clipShape(.rect(cornerRadius: 14))
            }
        }
        .frame(maxWidth: .infinity, alignment: line.role == "user" ? .trailing : .leading)
    }
}

/// LLM이 만든 영어 프롬프트를 고친 뒤 생성 시작
struct SceneDraftSheet: View {
    @Environment(\.dismiss) private var dismiss
    let draft: SceneToImageCoordinator.Draft
    let start: (String) -> Void
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextField("프롬프트", text: $text, axis: .vertical).lineLimit(3...8)
            } footer: {
                Text("시작하면 언어 모델을 메모리에서 내리고 이미지 모델을 올려요. 끝나면 이미지 모델도 내려요.")
            }
        }
        .navigationTitle("장면 이미지")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("생성 시작") { start(text) }.disabled(text.isEmpty)
            }
        }
        .onAppear { text = draft.prompt }
    }
}
