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
    private let downloader = VaultDownloader.shared
    @AppStorage("vaultBlur") private var blur = true
    @AppStorage("vaultSort") private var sortRaw = SortKey.added.rawValue
    @State private var selectedTags: Set<String> = []
    @State private var query = ""
    @State private var playing: PlayerTarget?
    @State private var importing = false
    @Bindable private var speaker = SpeakerGuard.shared
    @Bindable private var videoFill = VideoFillSettings.shared
    @State private var revealed: Set<UUID> = []
    @State private var tagEditing: VaultMediaItem?
    @State private var renaming: VaultMediaItem?
    @State private var newName = ""
    @State private var deleting: VaultMediaItem?
    @State private var showFeed = false
    @State private var feedInitialFilter: HighlightFeedBuilder.FeedFilter = .all
    @State private var feedLoopClip = true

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

    /// 영상별 구간 수 (카드마다 전체를 훑지 않게 한 번에 계산)
    private var clipCounts: [UUID: Int] { Dictionary(allClips.map { ($0.mediaID, 1) }, uniquingKeysWith: +) }
    /// 릴·피드에 쓸 구간이 있는지 (구간 목록 전체를 만들지 않고 확인)
    private var hasHighlights: Bool { !allClips.isEmpty || hasHeatmapPeaks }
    private var hasHeatmapPeaks: Bool { heatmaps.contains { $0.buckets.contains { $0 > 0 } } }

    var body: some View {
        let counts = clipCounts
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !downloader.jobs.isEmpty { downloads }
                if !items.isEmpty { playModes }
                if !allTags.isEmpty { tagChips }
                if items.isEmpty {
                    ContentUnavailableView("보관함이 비어 있어요", systemImage: "film.stack",
                                           description: Text("사이트 브라우저에서 영상을 찾으면 ‘로컬 저장’ 버튼이 떠요. 오른쪽 위 + 로 파일 앱의 영상도 가져올 수 있어요."))
                        .padding(.top, 40)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
                        ForEach(shown) { item in
                            MediaCard(item: item, blurred: blur && !revealed.contains(item.id),
                                      clipCount: counts[item.id] ?? 0)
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
        .background(AppTheme.bgBase)
        // 썸네일이 비어 있는 영상(HLS·.movpkg 포함)은 들어올 때 뒤에서 다시 만듦
        .task(id: items.count) { await ThumbRepair.shared.run(items) }
        .onAppear { VaultDownloader.shared.unseenFinished = 0 }
        .searchable(text: $query, prompt: "제목·태그 검색")
        .navigationTitle("보관함")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("정렬", selection: $sortRaw) {
                        ForEach(SortKey.allCases) { Text(verbatim: $0.rawValue).tag($0.rawValue) }
                    }
                    Toggle(isOn: $blur) { Label("썸네일 가리기 (눌러서 잠깐 보기)", systemImage: "eye.slash") }
                    Toggle(isOn: $speaker.enabled) {
                        Label("스피커면 무음으로 시작 (이어폰만 소리)", systemImage: "speaker.slash")
                    }
                    Toggle(isOn: $videoFill.fill) {
                        Label("세로로 볼 때 9:16으로 채우기 (두 손가락으로도)", systemImage: "rectangle.portrait.arrowtriangle.2.outward")
                    }
                    Toggle(isOn: $videoFill.followPerson) {
                        Label("채울 때 사람 쪽으로 맞추기", systemImage: "person.crop.rectangle")
                    }
                    .disabled(!videoFill.fill)
                    Divider()
                    Button { importing = true } label: { Label("파일 앱에서 영상 가져오기", systemImage: "folder") }
                } label: { Label("정렬·보기", systemImage: "ellipsis") }
            }
        }
        .fullScreenCover(item: $playing) { t in
            ABLoopPlayerView(mode: t.mode, context: ctx)
        }
        .fullScreenCover(isPresented: $showFeed) {
            HighlightShortsFeedView(filter: feedInitialFilter, loopClip: feedLoopClip)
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

    /// 세로 피드 + 하이라이트 릴을 하나의 통합 피드로 열기
    private var playModes: some View {
        HStack(spacing: 10) {
            modeButton("rectangle.stack.fill", "통합 하이라이트 피드", "전체 클립·히트맵 피크를 순서/셔플로 넘겨 봐요") {
                feedInitialFilter = .all
                feedLoopClip = true
                showFeed = true
            }
            .disabled(!hasHighlights)
            modeButton("flame.fill", "히트맵 피크 릴", "자주 본 구간만 모아서 바로 재생해요") {
                feedInitialFilter = .heatmapPeaks
                feedLoopClip = false
                showFeed = true
            }
            .disabled(!hasHeatmapPeaks)
        }
        .overlay(alignment: .bottom) {
            if !hasHighlights {
                MicroCaption("영상을 보거나 A-B 구간을 저장하면 켜져요.", color: AppTheme.textTertiary)
                    .offset(y: 22)
            }
        }
        .padding(.bottom, hasHighlights ? 0 : 18)
    }

    private func modeButton(_ icon: String, _ title: String, _ caption: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(AppTheme.neonViolet)
                Text(verbatim: title).font(.system(size: 15, weight: .bold)).foregroundStyle(AppTheme.textPrimary)
                Text(verbatim: caption).font(AppTheme.caption).foregroundStyle(AppTheme.textSecondary).lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(AppTheme.bgElevated, in: .rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(AppTheme.borderHairline, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(caption)
    }

    /// 내려받기 진행: 지금 몇 단계인지와 실패 이유(HTTP 상태 코드)까지 보여 줌
    private var downloads: some View {
        BentoCard(accent: AppTheme.neonViolet) {
            SectionHeaderRow(title: "저장 중", term: "HLS") {
                Button("정리") { downloader.clearFinished() }.font(.system(size: 14, weight: .semibold))
            }
            ForEach(downloader.jobs) { j in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: j.title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary).lineLimit(1)
                    if let f = j.failed {
                        MicroCaption(f, color: AppTheme.neonCrimson)
                            .textSelection(.enabled)
                    } else if j.done {
                        StatusPill(text: "완료", color: AppTheme.neonGreen, icon: "checkmark")
                    } else {
                        ProgressView(value: j.progress).tint(AppTheme.neonViolet)
                        MicroCaption(j.stage)
                    }
                }
            }
        }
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
        HighlightSource.build(items: items, clips: allClips, heatmaps: heatmaps)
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

/// 보관함 썸네일 기억 (앱이 켜져 있는 동안)
/// 썸네일이 없거나 깨진 영상을 보관함에 들어올 때 뒤에서 하나씩 다시 만듦 (앱을 켠 동안 영상마다 한 번)
@MainActor
@Observable
final class ThumbRepair {
    static let shared = ThumbRepair()
    /// 다시 만든 횟수: 카드가 이 값이 바뀌면 이미지를 새로 읽음
    private(set) var generation: [UUID: Int] = [:]
    @ObservationIgnored private var tried: Set<UUID> = []
    @ObservationIgnored private var running = false

    static func needsThumb(_ item: VaultMediaItem) -> Bool {
        guard let u = item.thumbnailURL else { return true }
        return !FileManager.default.fileExists(atPath: u.path)
    }

    /// 목록 전체에서 썸네일 없는 것만 차례로
    func run(_ items: [VaultMediaItem]) async {
        guard !running else { return }
        running = true
        defer { running = false }
        for item in items where !tried.contains(item.id) && Self.needsThumb(item) {
            if Task.isCancelled { break }
            await repair(item)
        }
    }

    /// 한 개 (파일이 있는데 열리지 않을 때도)
    func repair(_ item: VaultMediaItem) async {
        guard !tried.contains(item.id) else { return }
        tried.insert(item.id)
        if await VaultFiles.finalize(item) {
            generation[item.id, default: 0] += 1
            try? item.modelContext?.save()
        }
    }
}

enum ThumbCache {
    static let shared: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 300
        return c
    }()
}

private struct MediaCard: View {
    let item: VaultMediaItem
    let blurred: Bool
    let clipCount: Int
    @State private var thumb: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.secondary.opacity(0.15)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    ZStack {
                        if let img = thumb {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .blur(radius: blurred ? 16 : 0)
                        } else {
                            Image(systemName: "film").font(.title3).foregroundStyle(.secondary)
                        }
                        if blurred {
                            Image(systemName: "eye.slash").font(.callout).foregroundStyle(.white.opacity(0.9))
                        }
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if clipCount > 0 {
                        Label("\(clipCount)", systemImage: "scissors")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if item.durationSec > 0 {
                        Text(verbatim: duration)
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                }
            Text(verbatim: item.title).font(.caption.weight(.medium)).foregroundStyle(AppTheme.textPrimary).lineLimit(1)
            if item.rating > 0 || !item.tags.isEmpty {
                HStack(spacing: 4) {
                    if item.rating > 0 {
                        Text(verbatim: String(repeating: "★", count: item.rating))
                            .font(.system(size: 9))
                            .foregroundStyle(.yellow)
                    }
                    if !item.tags.isEmpty {
                        Text(verbatim: item.tags.joined(separator: "·"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        // 썸네일을 매번 디스크에서 다시 읽으면 스크롤·갱신 때 보였다 안 보였다 해서, 한 번 읽어 기억하고
        // 썸네일이 없거나 깨졌으면 다시 만든다
        .task(id: (item.thumbnailFileName ?? item.id.uuidString) + "#\(ThumbRepair.shared.generation[item.id] ?? 0)") {
            if let c = ThumbCache.shared.object(forKey: item.id.uuidString as NSString) { thumb = c; return }
            if let u = item.thumbnailURL,
               let img = await Task.detached(priority: .utility, operation: { UIImage(contentsOfFile: u.path) }).value {
                ThumbCache.shared.setObject(img, forKey: item.id.uuidString as NSString)
                thumb = img
            } else if item.thumbnailURL != nil {
                // 파일이 깨졌으면 다시 만듦 (없는 건 목록이 뒤에서 차례로 만듦)
                await ThumbRepair.shared.repair(item)
            }
        }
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
            .oledBackground()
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
