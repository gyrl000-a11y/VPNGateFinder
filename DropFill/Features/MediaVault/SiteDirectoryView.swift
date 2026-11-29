import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 사이트 목록 백업용 형식
struct SiteExport: Codable, Equatable {
    var title: String
    var url: String
    var category: String
    var tags: [String]
    var requiresVPN: Bool
    var customUserAgent: String?
    var sortOrder: Int
    var isFavorite: Bool

    init(_ s: BookmarkSite) {
        title = s.title; url = s.urlString; category = s.category; tags = s.tags
        requiresVPN = s.requiresVPN; customUserAgent = s.customUserAgent
        sortOrder = s.sortOrder; isFavorite = s.isFavorite
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        url = try c.decode(String.self, forKey: .url)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        requiresVPN = try c.decodeIfPresent(Bool.self, forKey: .requiresVPN) ?? false
        customUserAgent = try c.decodeIfPresent(String.self, forKey: .customUserAgent)
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
    }
}

struct JSONFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SiteDirectoryView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: [SortDescriptor(\BookmarkSite.sortOrder), SortDescriptor(\BookmarkSite.title)]) private var sites: [BookmarkSite]
    @ObservedObject private var vpn = VPNStatusMonitor.shared
    @State private var query = ""
    @State private var editing: BookmarkSite?
    @State private var adding = false
    @State private var showSettings = false
    @State private var exportDoc: JSONFile?
    @State private var importing = false
    @State private var message: String?

    private var filtered: [BookmarkSite] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? sites : sites.filter {
            $0.title.lowercased().contains(q) || $0.urlString.lowercased().contains(q)
                || $0.category.lowercased().contains(q) || $0.tags.contains { $0.lowercased().contains(q) }
        }
        return base.sorted { ($0.isFavorite ? 0 : 1, $0.sortOrder) < ($1.isFavorite ? 0 : 1, $1.sortOrder) }
    }

    private struct SiteGroup: Identifiable {
        let name: String
        let items: [BookmarkSite]
        var id: String { name }
    }

    private var groups: [SiteGroup] {
        let favs = filtered.filter(\.isFavorite)
        let rest = Dictionary(grouping: filtered.filter { !$0.isFavorite }) { $0.category.isEmpty ? "분류 없음" : $0.category }
        var out: [SiteGroup] = favs.isEmpty ? [] : [SiteGroup(name: "즐겨찾기", items: favs)]
        out += rest.keys.sorted().map { SiteGroup(name: $0, items: rest[$0] ?? []) }
        return out
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Circle().fill(vpn.isOn ? Color.green : Color.secondary.opacity(0.5)).frame(width: 9, height: 9)
                    Text(vpn.isOn ? "VPN 연결됨" : "VPN 꺼짐").font(.subheadline.weight(.medium))
                    Spacer()
                    if !vpn.isOn, VPNStatusMonitor.launchURL(from: vpn.launchURLString) != nil {
                        Button("켜기") { vpn.launchVPN() }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }

            if sites.isEmpty {
                Section {
                    Text("자주 가는 사이트를 직접 추가해 두면 여기서 바로 열어요. 앱에 미리 들어 있는 주소는 없어요.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }

            ForEach(groups) { group in
                let items = group.items
                Section(group.name) {
                    ForEach(items) { s in
                        NavigationLink {
                            StealthBrowserView(site: s, url: s.url)
                        } label: {
                            SiteRow(site: s)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { ctx.delete(s); try? ctx.save() } label: { Label("삭제", systemImage: "trash") }
                            Button { editing = s } label: { Label("편집", systemImage: "pencil") }.tint(.blue)
                        }
                        .swipeActions(edge: .leading) {
                            Button { s.isFavorite.toggle(); try? ctx.save() } label: {
                                Label(s.isFavorite ? "즐겨찾기 해제" : "즐겨찾기", systemImage: s.isFavorite ? "star.slash" : "star")
                            }
                            .tint(.yellow)
                        }
                    }
                    .onMove { from, to in move(items, from: from, to: to) }
                }
            }

            Section {
                NavigationLink {
                    StealthBrowserView(site: nil, url: nil)
                } label: {
                    Label("빈 브라우저 열기", systemImage: "safari")
                }
            } footer: {
                Text("모든 브라우저는 비영구 세션이라 사파리 기록·쿠키·자동완성과 섞이지 않아요. 불꽃 버튼으로 언제든 완전히 지울 수 있어요.")
            }
        }
        .searchable(text: $query, prompt: "사이트·태그 검색")
        .navigationTitle("사이트")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("사이트 추가")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { exportSites() } label: { Label("JSON으로 내보내기", systemImage: "square.and.arrow.up") }
                    Button { importing = true } label: { Label("JSON 가져오기", systemImage: "square.and.arrow.down") }
                    Divider()
                    Button { showSettings = true } label: { Label("브라우저 설정", systemImage: "gearshape") }
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .sheet(isPresented: $adding) { SiteEditSheet(site: nil) }
        .sheet(item: $editing) { s in SiteEditSheet(site: s) }
        .sheet(isPresented: $showSettings) { BrowserSettingsSheet() }
        .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }),
                      document: exportDoc, contentType: .json, defaultFilename: "sites") { r in
            if case .success = r { message = "사이트 \(sites.count)개를 내보냈어요" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in importSites(r) }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("확인", role: .cancel) {}
        }
        .onAppear { vpn.refresh() }
    }

    private func move(_ items: [BookmarkSite], from: IndexSet, to: Int) {
        var arr = items
        arr.move(fromOffsets: from, toOffset: to)
        for (i, s) in arr.enumerated() { s.sortOrder = i }
        try? ctx.save()
    }

    private func exportSites() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(sites.map(SiteExport.init)) { exportDoc = JSONFile(data: d) }
    }

    private func importSites(_ r: Result<URL, Error>) {
        guard case .success(let url) = r else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([SiteExport].self, from: d) else {
            message = "사이트 목록 파일을 읽지 못했어요"
            return
        }
        let existing = Set(sites.map { $0.urlString.lowercased() })
        var added = 0
        for e in list where !existing.contains(e.url.lowercased()) && SiteURL.normalize(e.url) != nil {
            let s = BookmarkSite(title: e.title, urlString: e.url, category: e.category, tags: e.tags,
                                 requiresVPN: e.requiresVPN, sortOrder: e.sortOrder)
            s.customUserAgent = e.customUserAgent
            s.isFavorite = e.isFavorite
            ctx.insert(s)
            added += 1
        }
        try? ctx.save()
        message = "\(added)개를 가져왔어요" + (list.count > added ? " (이미 있는 \(list.count - added)개 제외)" : "")
    }
}

private struct SiteRow: View {
    let site: BookmarkSite
    var body: some View {
        HStack(spacing: 12) {
            Text(String(site.title.prefix(1)).uppercased())
                .font(.headline)
                .frame(width: 34, height: 34)
                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(site.title.isEmpty ? site.urlString : site.title).lineLimit(1)
                Text(site.url?.host ?? site.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if site.requiresVPN {
                Image(systemName: "lock.shield").foregroundStyle(.secondary).accessibilityLabel("VPN 필요")
            }
        }
    }
}

private struct SiteEditSheet: View {
    let site: BookmarkSite?
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var url = ""
    @State private var category = ""
    @State private var tags = ""
    @State private var requiresVPN = false
    @State private var ua = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("이름", text: $title)
                    TextField("주소 (example.com)", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    if !url.isEmpty && SiteURL.normalize(url) == nil {
                        Text("주소 형식이 맞지 않아요.").foregroundStyle(.red)
                    }
                }
                Section {
                    TextField("분류", text: $category)
                    TextField("태그 (쉼표로 구분)", text: $tags).textInputAutocapitalization(.never)
                    Toggle("VPN을 켠 뒤에만 열기", isOn: $requiresVPN)
                }
                Section {
                    TextField("비우면 기본값", text: $ua, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("User-Agent")
                }
            }
            .navigationTitle(site == nil ? "사이트 추가" : "사이트 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { save(); dismiss() }.disabled(SiteURL.normalize(url) == nil)
                }
            }
            .onAppear {
                guard let s = site else { return }
                title = s.title; url = s.urlString; category = s.category
                tags = s.tags.joined(separator: ", "); requiresVPN = s.requiresVPN; ua = s.customUserAgent ?? ""
            }
        }
    }

    private func save() {
        let tagList = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let name = title.trimmingCharacters(in: .whitespaces).isEmpty ? (SiteURL.normalize(url)?.host ?? url) : title
        let s = site ?? {
            let n = BookmarkSite(title: name, urlString: url)
            n.sortOrder = Int(Date().timeIntervalSince1970)
            ctx.insert(n)
            return n
        }()
        s.title = name
        s.urlString = url.trimmingCharacters(in: .whitespacesAndNewlines)
        s.category = category.trimmingCharacters(in: .whitespaces)
        s.tags = tagList
        s.requiresVPN = requiresVPN
        s.customUserAgent = ua.isEmpty ? nil : ua
        try? ctx.save()
    }
}

private struct BrowserSettingsSheet: View {
    @ObservedObject private var vpn = VPNStatusMonitor.shared
    @Environment(\.dismiss) private var dismiss
    @State private var launch = ""
    @State private var proxy = BrowserProxy.saved
    @State private var domains = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("단축어 이름 또는 앱 주소", text: $launch)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("VPN 켜기 버튼")
                } footer: {
                    Text("단축어 앱에서 VPN을 켜는 단축어(예: '설정 → VPN 켜기' 동작)를 만들고 그 이름을 적으면 원탭으로 실행해요. 또는 VPN 앱의 URL 스킴(예: someapp://)을 적어도 돼요.")
                }
                Section {
                    Picker("종류", selection: $proxy.kind) {
                        Text("끔").tag(BrowserProxy.Kind.off)
                        Text("SOCKS5").tag(BrowserProxy.Kind.socks5)
                        Text("HTTP").tag(BrowserProxy.Kind.http)
                    }
                    if proxy.kind != .off {
                        TextField("서버 주소", text: $proxy.host)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("포트", value: $proxy.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                    }
                } header: {
                    Text("브라우저 프록시")
                } footer: {
                    Text("이 앱 브라우저의 접속만 프록시를 거쳐요. 새로 연 브라우저부터 적용돼요.")
                }
                Section {
                    TextField("예: ads.example.com, tracker.example.net", text: $domains, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("추가 차단 도메인")
                } footer: {
                    Text("기본 광고·추적·팝업 차단 규칙에 더해 막을 도메인이에요. 하위 도메인까지 막혀요.")
                }
            }
            .navigationTitle("브라우저 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") {
                        vpn.launchURLString = launch
                        BrowserProxy.saved = proxy
                        AdBlockRuleLoader.customDomains = domains
                            .split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == " " })
                            .map(String.init).filter { AdBlockRuleLoader.rule(forDomain: $0) != nil }
                        dismiss()
                    }
                }
            }
            .onAppear {
                launch = vpn.launchURLString
                domains = AdBlockRuleLoader.customDomains.joined(separator: ", ")
            }
        }
    }
}
