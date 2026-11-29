import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 로컬 보관함: 태그 필터, 별점, 정렬, 썸네일 가림, 하이라이트 릴
struct VaultListView: View {
    enum SortKey: String, CaseIterable, Identifiable {
        case added = "최근 추가", played = "최근 재생", rating = "별점", length = "길이"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var ctx
    @Query(sort: \VaultMediaItem.createdAt, order: .reverse) private var items: [VaultMediaItem]
    @Query private var allClips: [MediaClip]
    @Query private var heatmaps: [MediaWatchHeatmap]
    @ObservedObject private var downloader = VaultDownloader.shared
    @AppStorage("vaultBlur") private var blur = true
    @AppStorage("vaultSort") private var sortRaw = SortKey.added.rawValue
    @State private var selectedTags: Set<String> = []
    @State private var query = ""
    @State private var playing: PlayerTarget?
    @State private var importing = false
    @State private var revealed: Set<UUID> = []
    @State private var tagEditing: VaultMediaItem?
    @State private var renaming: VaultMediaItem?
    @State private var newName = ""
    @State private var deleting: VaultMediaItem?

    struct PlayerTarget: Identifiable {
        let id = UUID()
        let mode: ABPlayerModel.Mode
    }

    private var sortKey: SortKey { SortKey(rawValue: sortRaw) ?? .added }
    private var allTags: [String] { Array(Set(items.flatMap(\.tags))).sorted() }

    private var shown: [VaultMediaItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var list = items.filter { i in
            (selectedTags.isEmpty || selectedTags.isSubset(of: Set(i.tags)))
                && (q.isEmpty || i.title.lowercased().contains(q) || i.tags.contains { $0.lowercased().contains(q) })
        }
        switch sortKey {
        case .added: break
        case .played: list.sort { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        case .rating: list.sort { $0.rating > $1.rating }
        case .length: list.sort { $0.durationSec > $1.durationSec }
        }
        return list
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !downloader.jobs.isEmpty { downloads }
                if !allTags.isEmpty { tagChips }
                if items.isEmpty {
                    ContentUnavailableView("보관함이 비어 있어요", systemImage: "film.stack",
                                           description: Text("사이트 브라우저에서 영상을 찾으면 ‘로컬 저장’ 버튼이 떠요. 오른쪽 위 + 로 파일 앱의 영상도 가져올 수 있어요."))
                        .padding(.top, 40)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 16) {
                        ForEach(shown) { item in
                            MediaCard(item: item, blurred: blur && !revealed.contains(item.id),
                                      clipCount: allClips.filter { $0.mediaID == item.id }.count)
                                .onTapGesture {
                                    if blur && !revealed.contains(item.id) { revealed.insert(item.id) }
                                    else { playing = PlayerTarget(mode: .single(item)) }
                                }
                                .contextMenu { menu(for: item) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .searchable(text: $query, prompt: "제목·태그 검색")
        .navigationTitle("보관함")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { playReel() } label: { Image(systemName: "sparkles.tv") }
                    .accessibilityLabel("하이라이트 릴")
                    .disabled(reelClips().isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("정렬", selection: $sortRaw) {
                        ForEach(SortKey.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Toggle("썸네일 가리기", isOn: $blur)
                    Divider()
                    Button { importing = true } label: { Label("파일에서 가져오기", systemImage: "folder") }
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .fullScreenCover(item: $playing) { t in
            ABLoopPlayerView(mode: t.mode, context: ctx)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video, .mpeg4Movie],
                      allowsMultipleSelection: true) { r in importFiles(r) }
        .sheet(item: $tagEditing) { i in TagEditSheet(item: i, known: allTags) }
        .alert("이름 바꾸기", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("이름", text: $newName)
            Button("취소", role: .cancel) {}
            Button("저장") { renaming?.title = newName; try? ctx.save() }
        }
        .confirmationDialog("이 영상을 지울까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("영상과 구간 삭제", role: .destructive) { if let d = deleting { delete(d) } }
        } message: {
            Text("기기에서 파일이 지워지고 되돌릴 수 없어요.")
        }
        .onDisappear { revealed = [] }
    }

    private var downloads: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("저장 중").font(.headline)
                Spacer()
                Button("정리") { downloader.clearFinished() }.font(.subheadline)
            }
            ForEach(downloader.jobs) { j in
                VStack(alignment: .leading, spacing: 4) {
                    Text(j.title).font(.subheadline).lineLimit(1)
                    if let f = j.failed {
                        Text(f).font(.caption).foregroundStyle(.red)
                    } else if j.done {
                        Label("완료", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                    } else {
                        ProgressView(value: j.progress)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var tagChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(allTags, id: \.self) { t in
                    let on = selectedTags.contains(t)
                    Button {
                        if on { selectedTags.remove(t) } else { selectedTags.insert(t) }
                    } label: {
                        Text(t).font(.subheadline.weight(on ? .semibold : .regular))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(on ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for item: VaultMediaItem) -> some View {
        Menu("별점") {
            ForEach(0...5, id: \.self) { n in
                Button(n == 0 ? "없음" : String(repeating: "★", count: n)) { item.rating = n; try? ctx.save() }
            }
        }
        Button { tagEditing = item } label: { Label("태그", systemImage: "tag") }
        Button { newName = item.title; renaming = item } label: { Label("이름 바꾸기", systemImage: "pencil") }
        Button(role: .destructive) { deleting = item } label: { Label("삭제", systemImage: "trash") }
    }

    /// 저장한 구간 + 히트맵 피크 구간을 모두 모아 릴로 재생
    private func reelClips() -> [PlayableClip] {
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var out = allClips.compactMap { c -> PlayableClip? in
            guard let m = byID[c.mediaID] else { return nil }
            return PlayableClip(id: c.id, mediaID: m.id, fileURL: m.fileURL, title: c.label.isEmpty ? m.title : c.label,
                                start: c.startSec, end: c.endSec, rating: c.rating, lastPlayedAt: c.lastPlayedAt)
        }
        for h in heatmaps {
            guard let m = byID[h.mediaID] else { continue }
            for r in HeatmapMath.peakRanges(h.buckets, duration: m.durationSec) {
                out.append(PlayableClip(id: UUID(), mediaID: m.id, fileURL: m.fileURL, title: m.title,
                                        start: r.lowerBound, end: r.upperBound, rating: m.rating,
                                        lastPlayedAt: m.lastPlayedAt, isAuto: true))
            }
        }
        return out
    }

    private func playReel() {
        let c = reelClips()
        guard !c.isEmpty else { return }
        playing = PlayerTarget(mode: .reel(c))
    }

    private func importFiles(_ r: Result<[URL], Error>) {
        guard case .success(let urls) = r else { return }
        for u in urls {
            guard let name = try? VaultFiles.importFile(u) else { continue }
            let item = VaultMediaItem(title: u.deletingPathExtension().lastPathComponent, localFileName: name)
            item.sourceSiteName = "파일 앱"
            ctx.insert(item)
            try? ctx.save()
            Task { await VaultFiles.finalize(item); try? ctx.save() }
        }
    }

    private func delete(_ item: VaultMediaItem) {
        let id = item.id
        VaultFiles.delete(item)
        for c in allClips where c.mediaID == id { ctx.delete(c) }
        for h in heatmaps where h.mediaID == id { ctx.delete(h) }
        ctx.delete(item)
        try? ctx.save()
    }
}

private struct MediaCard: View {
    let item: VaultMediaItem
    let blurred: Bool
    let clipCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.secondary.opacity(0.15)
                if let u = item.thumbnailURL, let img = UIImage(contentsOfFile: u.path) {
                    Image(uiImage: img).resizable().scaledToFill()
                        .blur(radius: blurred ? 18 : 0)
                } else {
                    Image(systemName: "film").font(.title).foregroundStyle(.secondary)
                }
                if blurred {
                    Image(systemName: "eye.slash").font(.title3).foregroundStyle(.white.opacity(0.9))
                }
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if item.durationSec > 0 {
                    Text(duration).font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(6)
                }
            }
            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
            HStack(spacing: 6) {
                if item.rating > 0 {
                    Text(String(repeating: "★", count: item.rating)).font(.caption2).foregroundStyle(.yellow)
                }
                if clipCount > 0 {
                    Label("\(clipCount)", systemImage: "scissors").font(.caption2).foregroundStyle(.secondary)
                }
                if !item.tags.isEmpty {
                    Text(item.tags.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var duration: String {
        let t = Int(item.durationSec)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

private struct TagEditSheet: View {
    let item: VaultMediaItem
    let known: [String]
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var tags: Set<String> = []
    @State private var newTag = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("새 태그", text: $newTag).textInputAutocapitalization(.never)
                        Button("추가") {
                            let t = newTag.trimmingCharacters(in: .whitespaces)
                            if !t.isEmpty { tags.insert(t) }
                            newTag = ""
                        }
                    }
                }
                Section {
                    ForEach(Array(Set(known).union(tags)).sorted(), id: \.self) { t in
                        Button {
                            if tags.contains(t) { tags.remove(t) } else { tags.insert(t) }
                        } label: {
                            HStack {
                                Text(t).foregroundStyle(.primary)
                                Spacer()
                                if tags.contains(t) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("태그")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { item.tags = tags.sorted(); try? ctx.save(); dismiss() }
                }
            }
            .onAppear { tags = Set(item.tags) }
        }
        .presentationDetents([.medium, .large])
    }
}
