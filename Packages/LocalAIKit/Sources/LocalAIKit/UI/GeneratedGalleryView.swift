import FilmCameraKit
import SwiftData
import SwiftUI

/// 보관함에 저장한 생성 이미지
struct GeneratedGalleryView: View {
    @Query(sort: \GeneratedImageItem.createdAt, order: .reverse) private var items: [GeneratedImageItem]
    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 2)]

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView("아직 없어요", systemImage: "photo.on.rectangle",
                                       description: Text("이미지 만들기에서 생성하면 여기에 모여요."))
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(items) { item in
                            NavigationLink { GeneratedImageDetail(item: item) } label: {
                                Thumb(url: item.fileURL)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("생성한 이미지")
    }
}

struct Thumb: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: url) {
                image = await Task.detached { UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 300, height: 300)) }.value
            }
    }
}

struct GeneratedImageDetail: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    let item: GeneratedImageItem
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDelete = false

    var body: some View {
        List {
            Section {
                if let img = UIImage(contentsOfFile: item.fileURL.path) {
                    Image(uiImage: img).resizable().scaledToFit().listRowInsets(EdgeInsets())
                }
            }
            Section {
                Text(item.prompt).textSelection(.enabled)
                if !item.negativePrompt.isEmpty {
                    LabeledContent("제외", value: item.negativePrompt)
                }
                LabeledContent("모델", value: item.modelName)
                LabeledContent("시드", value: String(item.seed))
                LabeledContent("크기", value: "\(item.width) × \(item.height)")
            }
            Section {
                Menu {
                    ForEach(FilmPreset.builtIns) { p in
                        Button(p.name) { develop(p) }
                    }
                } label: {
                    Label(busy ? "현상 중…" : "필름 현상 적용", systemImage: "camera.filters")
                }
                .disabled(busy)
                NavigationLink { ImageGeneratorView(prompt: item.prompt) } label: {
                    Label("이 프롬프트로 다시 만들기", systemImage: "arrow.clockwise")
                }
            } footer: {
                Text("필름 현상은 AI 모델을 메모리에서 내린 뒤 필름 카메라 파이프라인으로 그레인·할레이션을 입혀 새 이미지로 저장해요.")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            Section {
                Button("삭제", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(item.createdAt.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("이미지를 지울까요? 되돌릴 수 없어요.", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("삭제", role: .destructive) {
                try? FileManager.default.removeItem(at: item.fileURL)
                ctx.delete(item)
                try? ctx.save()
                dismiss()
            }
        }
    }

    func develop(_ p: FilmPreset) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { _ = try await LocalDiffusionEngine.applyFilm(item, preset: p, context: ctx) } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
